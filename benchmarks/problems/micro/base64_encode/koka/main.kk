// Encode the generated ASCII bytes using standard Base64 and padding.
import std/os/env
import std/core/vector

fun arg(i : int) : <ndet,exn> string
  match get-args()[i]
    Just(s) -> s
    Nothing -> throw("missing argument")

fun number(s : string) : exn int
  match s.parse-int
    Just(n) -> n
    Nothing -> throw("invalid number")


fun encode(text : string) : <div,exn> string
  val alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".vector
  val data = text.vector
  fun byte(i : int)
    if i < data.length then data[i].int else 0
  vector-init((data.length + 2) / 3 * 4,fn(i)
    val j = (i / 4) * 3
    match i % 4
      0 -> alphabet[byte(j) / 4]
      1 -> alphabet[(byte(j) % 4) * 16 + byte(j + 1) / 16]
      2 -> if j + 1 < data.length then alphabet[(byte(j + 1) % 16) * 4 + byte(j + 2) / 64] else '='
      _ -> if j + 2 < data.length then alphabet[byte(j + 2) % 64] else '='
  ).string

pub fun main()
  val n = number(arg(0))
  val data = "Dark!#$%1234".repeat(n) ++ "x"
  val expected = "RGFyayEjJCUxMjM0".repeat(n) ++ "eA=="
  if encode(data) != expected then throw("Base64 encode mismatch")
  data.vector.length.println
