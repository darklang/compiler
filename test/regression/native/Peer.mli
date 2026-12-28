(* Loopback HTTP and TLS peer for integration checks. *)
val response : ?status:string -> ?headers:string -> string -> string

val withServer :
  ?tls:Tls.Config.own_cert -> (string -> string) -> (string -> 'a) -> 'a
