// Decode padded Base64 quartets and check all bytes of the ASCII vector.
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


fun decode(text : string) : <div,exn> string
  val alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".vector
  var table := vector-init(256,fn(_) 0)
  for(0,63) fn(i)
    table[alphabet[i].int] := i
  val data = text.vector
  val pad = if data[data.length - 2] == '=' then 2 elif data[data.length - 1] == '=' then 1 else 0
  vector-init(data.length / 4 * 3 - pad,fn(i)
    val j = (i / 3) * 4 + i % 3
    val a = table[data[j].int]
    val b = table[data[j + 1].int]
    match i % 3
      0 -> (a * 4 + b / 16).char
      1 -> (a % 16 * 16 + b / 4).char
      _ -> (a % 4 * 64 + b).char
  ).string

pub fun main()
  val n = number(arg(0))
  val data = "RGFyayEjJCUxMjM0".repeat(n) ++ "eA=="
  val expected = "Dark!#$%1234".repeat(n) ++ "x"
  val decoded = decode(data)
  if decoded != expected then throw("Base64 decode mismatch")
  decoded.vector.length.println
