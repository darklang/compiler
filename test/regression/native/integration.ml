(* Keep package and compiler outputs private to this run. *)
let () =
  match Array.to_list Sys.argv with
  | [ _; compiler; fixtures ] ->
      let compiler = Unix.realpath compiler
      and fixtures = Unix.realpath fixtures in
      Support.temporary (fun () ->
          Cli.test compiler;
          Packages.test compiler fixtures;
          Terminal.test compiler;
          Memory.test compiler)
  | _ -> failwith "Expected compiler and package fixture directory"
