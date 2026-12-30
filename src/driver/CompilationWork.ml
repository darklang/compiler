(* Count stage outputs and their consumers without retaining compiler IR.
   Digests identify candidates for investigation only. Code selection never
   consults these counters. *)
type translation =
  | LibraryBody
  | NoMatchingLibrary
  | MissingBody
  | DifferentBody
  | DifferentSymbols

type origin =
  | Library
  | PreparedInput
  | Specialization of string
  | Preamble of string
  | Package
  | Program of string
  | NativeLibrary

let label = function
  | Library -> "library"
  | PreparedInput -> "prepared input"
  | Specialization _ -> "specialization"
  | Preamble _ | Package -> "preamble"
  | Program file -> file
  | NativeLibrary -> "suite library"

type event = Link | Produce | Translate of translation

let reason = function
  | LibraryBody -> "libraryBody"
  | NoMatchingLibrary -> "noMatchingLibrary"
  | MissingBody -> "missingBody"
  | DifferentBody -> "differentBody"
  | DifferentSymbols -> "differentSymbols"

type counts = {
  mutable translations : int StringOrder.Map.t;
  mutable producers : int list;
  mutable linked : int;
  mutable firstProducer : string option;
  mutable firstConsumer : string option;
}

type production = {
  index : int;
  origin : origin;
  mutable missing : string list;
  mutable available : string list;
  mutable nativeMode : (bool * bool) option;
}

type t = {
  target : Platform.target;
  units : production Queue.t;
  products : (string * AST.functionId * string * string, counts) Hashtbl.t;
}

type producer = { report : t; unit : production }

let create target =
  { target; units = Queue.create (); products = Hashtbl.create 4096 }

(* A file can have several preambles and several compilation attempts per
   preamble. Give each invocation its own row, without retaining its context. *)
let start report origin =
  let unit =
    {
      index = Queue.length report.units;
      origin;
      missing = [];
      available = [];
      nativeMode = None;
    }
  in
  Queue.add unit report.units;
  { report; unit }

let requests producer registry specs =
  SpecializationIdentity.SpecSet.iter
    (fun ((name, args) as key) ->
      let unit = producer.unit in
      match SpecializationIdentity.SpecMap.find_opt key registry with
      | Some instance -> unit.available <- instance :: unit.available
      | None ->
          unit.missing <-
            SpecializationIdentity.specName name args :: unit.missing)
    specs

let observe producer stage id name body event =
  let t = producer.report in
  let fingerprint = Digest.to_hex (Digest.string (Marshal.to_string body [])) in
  let key = (stage, id, name, fingerprint) in
  let counts =
    match Hashtbl.find_opt t.products key with
    | Some c -> c
    | None ->
        let c =
          {
            translations = StringOrder.Map.empty;
            producers = [];
            linked = 0;
            firstProducer = None;
            firstConsumer = None;
          }
        in
        Hashtbl.add t.products key c;
        c
  in
  let origin = producer.unit.origin in
  let produced () =
    counts.producers <- producer.unit.index :: counts.producers;
    if counts.firstProducer = None then
      counts.firstProducer <- Some (label origin)
  in
  match event with
  | Link ->
      counts.linked <- counts.linked + 1;
      if counts.firstConsumer = None then
        counts.firstConsumer <- Some (label origin)
  | Produce -> produced ()
  | Translate why ->
      let count = function None -> Some 1 | Some n -> Some (n + 1) in
      counts.translations <-
        StringOrder.Map.update (reason why) count counts.translations;
      produced ()

let ssa producer =
  List.iter (fun (f : SSAANF.functionDef) ->
      observe producer "ssa" f.SSAANF.id f.SSAANF.name f Produce)

let allocated producer =
  List.iter (fun (f : LIR.functionDef) ->
      observe producer "allocated" f.LIR.id f.LIR.name f Produce)

let linked producer =
  List.iter (fun (f : LIR.functionDef) ->
      observe producer "allocated" f.LIR.id f.LIR.name f Link)

let arm64 event producer (options : ARM64CodeGenTypes.codeGenOptions)
    (f : LIR.functionDef) =
  if Option.is_none producer.unit.nativeMode then
    producer.unit.nativeMode <-
      Some
        ( options.ARM64CodeGenTypes.disableFreeList,
          options.ARM64CodeGenTypes.enableLeakCheck );
  observe producer "arm64" f.LIR.id f.LIR.name (options, f) event

let native why = arm64 (Translate why)
let nativeLink = arm64 Link

let unitRow unit =
  let kind, file =
    match unit.origin with
    | Program file -> ("program", Some file)
    | Preamble file -> ("preamble", Some file)
    | Specialization file -> ("specialization", Some file)
    | Package -> ("package", None)
    | (Library | PreparedInput | NativeLibrary) as origin -> (label origin, None)
  in
  let instances names = `List (List.rev_map (fun name -> `String name) names) in
  let mode =
    match unit.nativeMode with
    | Some (disabled, leaks) ->
        [
          ("disableFreeList", `Bool disabled); ("enableLeakCheck", `Bool leaks);
        ]
    | None -> []
  in
  `Assoc
    ([
       ("id", `Int unit.index);
       ("kind", `String kind);
       ("source", match file with None -> `Null | Some name -> `String name);
       ("missing", instances unit.missing);
       ("available", instances unit.available);
     ]
    @ mode)

let productRow ((stage, id, name, fingerprint), c) =
  let optional = function None -> `Null | Some name -> `String name in
  let translations =
    if stage = "arm64" then
      [
        ( "translations",
          `Assoc
            (StringOrder.Map.bindings c.translations
            |> List.map (fun (why, count) -> (why, `Int count))) );
      ]
    else []
  in
  let links =
    if stage <> "ssa" then
      [ ("links", `Int c.linked); ("firstConsumer", optional c.firstConsumer) ]
    else []
  in
  `Assoc
    ([
       ("stage", `String stage);
       ("id", `String (AST.functionIdString id));
       ("function", `String name);
       ("fingerprint", `String fingerprint);
       ("produced", `Int (List.length c.producers));
       ("producerIds", `List (List.rev_map (fun i -> `Int i) c.producers));
       ("firstProducer", optional c.firstProducer);
     ]
    @ links @ translations)

(* A full report contains hundreds of thousands of products. Serialize one
   row at a time instead of retaining a second copy of the entire report. *)
let write t path =
  Out_channel.with_open_bin path (fun channel ->
      let emit = output_string channel in
      let value json = emit (Yojson.Safe.to_string json) in
      let array row items =
        emit "[";
        Seq.iteri
          (fun i item ->
            if i > 0 then emit ",";
            value (row item))
          items;
        emit "]"
      in
      emit {|{"target":|};
      value (`String (Platform.targetName t.target));
      emit {|,"units":|};
      array unitRow (Queue.to_seq t.units);
      emit {|,"products":|};
      array productRow
        (Hashtbl.to_seq t.products |> List.of_seq |> List.sort compare
       |> List.to_seq);
      emit "}")
