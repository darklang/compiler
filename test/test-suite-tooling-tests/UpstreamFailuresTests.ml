(* Verify that partial test runs can safely prune the same list. *)
let testPartialUpdates () =
  let path = Filename.temp_file "upstream-failures-" ".list" in
  Fun.protect
    ~finally:(fun () -> Sys.remove path)
    (fun () ->
      Out_channel.with_open_text path (fun channel ->
          output_string channel "Tests.a\nTests.b\nTests.unrun\n");
      let first = UpstreamTestList.load path in
      let second = UpstreamTestList.load path in
      UpstreamTestList.removePassing first [ "Tests.a"; "Tests.new" ];
      UpstreamTestList.removePassing second [ "Tests.b" ];
      if TestFileIO.readAllLines path = [| "Tests.unrun" |] then Ok ()
      else Error "Expected both passes removed and the unrun test preserved")

let tests =
  [
    ( "partial runs remove only their observed passes from the list",
      testPartialUpdates );
  ]
