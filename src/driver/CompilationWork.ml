(* Count stage outputs and their consumers without retaining compiler IR.
   Digests identify candidates for investigation only. Code selection never
   consults these counters. *)
type counts = {
  mutable produced : int;
  mutable linked : int;
  mutable firstProducer : string option;
  mutable firstConsumer : string option;
}

type t = {
  target : Platform.target;
  products : (string * AST.functionId * string * string, counts) Hashtbl.t;
}

let create target = { target; products = Hashtbl.create 4096 }

let observe t stage id name body producer consumer =
  let fingerprint = Digest.to_hex (Digest.string (Marshal.to_string body [])) in
  let key = (stage, id, name, fingerprint) in
  let counts =
    match Hashtbl.find_opt t.products key with
    | Some c -> c
    | None ->
        let c =
          {
            produced = 0;
            linked = 0;
            firstProducer = None;
            firstConsumer = None;
          }
        in
        Hashtbl.add t.products key c;
        c
  in
  Option.iter
    (fun origin ->
      counts.produced <- counts.produced + 1;
      if counts.firstProducer = None then counts.firstProducer <- Some origin)
    producer;
  Option.iter
    (fun origin ->
      counts.linked <- counts.linked + 1;
      if counts.firstConsumer = None then counts.firstConsumer <- Some origin)
    consumer

let ssa t origin =
  List.iter (fun (f : SSAANF.functionDef) ->
      observe t "ssa" f.SSAANF.id f.SSAANF.name f (Some origin) None)

let allocated t origin =
  List.iter (fun (f : LIR.functionDef) ->
      observe t "allocated" f.LIR.id f.LIR.name f (Some origin) None)

let linked t consumer =
  List.iter (fun (f : LIR.functionDef) ->
      observe t "allocated" f.LIR.id f.LIR.name f None (Some consumer))

let native t origin options (f : LIR.functionDef) =
  observe t "arm64" f.LIR.id f.LIR.name (options, f) (Some origin) None

let nativeLink t consumer options (f : LIR.functionDef) =
  observe t "arm64" f.LIR.id f.LIR.name (options, f) None (Some consumer)

let write t path =
  let optional = function None -> `Null | Some name -> `String name in
  let rows =
    Hashtbl.to_seq t.products |> List.of_seq |> List.sort compare
    |> List.map (fun ((stage, id, name, fingerprint), c) ->
        let links =
          if stage <> "ssa" then
            [
              ("links", `Int c.linked);
              ("firstConsumer", optional c.firstConsumer);
            ]
          else []
        in
        `Assoc
          ([
             ("stage", `String stage);
             ("id", `String (AST.functionIdString id));
             ("function", `String name);
             ("fingerprint", `String fingerprint);
             ("produced", `Int c.produced);
             ("firstProducer", optional c.firstProducer);
           ]
          @ links))
  in
  Yojson.Safe.to_file path
    (`Assoc
       [
         ("target", `String (Platform.targetName t.target));
         ("products", `List rows);
       ])
