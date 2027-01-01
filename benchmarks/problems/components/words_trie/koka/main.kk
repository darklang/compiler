// Index generated ASCII words in a low-nibble-first trie.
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


type trie
  Empty
  Node(count : int, children : vector<trie>)

fun slots(n : int)
  ("word" ++ n.show).list.map(fn(c) [c.int % 16,c.int / 16]).concat

fun insert(tree : trie, path : list<int>) : <div,exn> trie
  match tree
    Empty -> insert(Node(0,vector-init(16,fn(_) Empty)),path)
    Node(count,children) ->
      match path
        Nil -> Node(count + 1,children)
        Cons(i,rest) ->
          var nodes := children
          nodes[i] := insert(nodes[i],rest)
          Node(count,nodes)

fun frequency(tree : trie, path : list<int>) : <div,exn> int
  match tree
    Empty -> 0
    Node(count,children) ->
      match path
        Nil -> count
        Cons(i,rest) -> frequency(children[i],rest)

pub fun main()
  val n = number(arg(0))
  val vocab = number(arg(1))
  var tree := Empty
  for(0,n - 1) fn(i)
    tree := insert(tree,slots((n - i) * 31 % vocab))
  var hash := 1
  for(0,vocab) fn(i)
    hash := (hash * 131 + frequency(tree,slots(vocab - i))) % 1000000007
  hash.println
