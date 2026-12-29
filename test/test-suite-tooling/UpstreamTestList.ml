(* Load qualified upstream test names and prune observed fixes from the failure list. *)
module Names = Dark_compiler.StringOrder.Set

type t = { path : string; names : Names.t }

let load path =
  let names = TestFileIO.readAllLines path |> Array.to_seq |> Names.of_seq in
  { path; names }

let contains failures name = Names.mem name failures.names

let write path names =
  let temporary, channel =
    Filename.open_temp_file ~temp_dir:(Filename.dirname path) ~perms:0o644
      "upstream-test-failures" ".tmp"
  in
  Fun.protect
    ~finally:(fun () ->
      close_out_noerr channel;
      if Sys.file_exists temporary then Sys.remove temporary)
    (fun () ->
      Names.iter (Printf.fprintf channel "%s\n") names;
      close_out channel;
      Sys.rename temporary path)

let removePassing { path; names } passing =
  let fixed = Names.inter names (Names.of_list passing) in
  if not (Names.is_empty fixed) then
    (* Filtered runs may finish concurrently. Read the latest list under the lock so
       one run cannot reintroduce a passing test removed by another. *)
    let lock =
      RepositoryTestFiles.scriptPath "TestResults/upstream-failures.lock"
    in
    let fd = Unix.openfile lock [ Unix.O_CREAT; Unix.O_WRONLY ] 0o600 in
    Fun.protect
      ~finally:(fun () -> Unix.close fd)
      (fun () ->
        Unix.lockf fd Unix.F_LOCK 0;
        let current = (load path).names in
        let remaining = Names.diff current fixed in
        if not (Names.equal current remaining) then write path remaining)
