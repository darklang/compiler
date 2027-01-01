// Index weighted title and body postings and rank Boolean query results.
import std/os/env
import std/core/vector

fun arg(i : int) : <ndet,exn> string
  match get-args()[i]
    Just(s) -> s
    Nothing -> throw("missing argument")


type hit
  Hit(doc : int, score : int)
type operation
  Union
  Intersect
  Exclude

// Separate chaining keeps postings for each term in descending document order.
fun bucket(term : string)
  term.list.foldl(0,fn(h,c) (h * 31 + c.int) % 257)

alias entries = list<(string,list<hit>)>

fun record-term(xs : entries, word : string, doc : int, weight : int) : div entries
  match xs
    Nil -> [(word,[Hit(doc,weight)])]
    Cons((key,hits),rest) | key == word ->
      val updated = match hits
        Cons(Hit(d,s),tail) | d == doc -> Cons(Hit(doc,s + weight),tail)
        _ -> Cons(Hit(doc,weight),hits)
      Cons((key,updated),rest)
    Cons(pair,rest) -> Cons(pair,record-term(rest,word,doc,weight))

fun index-docs(source : string) : <div,exn> vector<entries>
  var index := vector-init(257,fn(_) [])
  fun field(doc : int, text : string, weight : int)
    text.split(" ").foreach fn(word)
      if word != "" then
        val i = bucket(word)
        index[i] := record-term(index[i],word,doc,weight)
  source.split("\n").foreach-indexed fn(doc,line)
    match line.to-lower.split("\t")
      [title,body] ->
        field(doc,title,3)
        field(doc,body,1)
      _ -> throw("invalid document")
  index

fun merge(op : operation, a : list<hit>, b : list<hit>) : div list<hit>
  match (a,b)
    (Nil,_) -> match op
      Union -> b
      _ -> []
    (_,Nil) -> match op
      Intersect -> []
      _ -> a
    (Cons(x,xs),Cons(y,ys)) ->
      if x.doc == y.doc then
        val rest = merge(op,xs,ys)
        match op
          Exclude -> rest
          _ -> Cons(Hit(x.doc,x.score + y.score),rest)
      elif x.doc > y.doc then
        val rest = merge(op,xs,b)
        match op
          Intersect -> rest
          _ -> Cons(x,rest)
      else
        val rest = merge(op,a,ys)
        match op
          Union -> Cons(y,rest)
          _ -> rest

fun ranked(xs : list<hit>, suffix : list<hit>) : div list<hit>
  match xs
    Nil -> suffix
    Cons(pivot,rest) ->
      fun place(parts : (list<hit>,list<hit>), h : hit)
        val (left,right) = parts
        if h.score > pivot.score || (h.score == pivot.score && h.doc < pivot.doc) then
          (Cons(h,left),right)
        else (left,Cons(h,right))
      val (before,after) = rest.foldl(([],[]),place)
      val tail = ranked(after,suffix)
      ranked(before,Cons(pivot,tail))

fun search(index : vector<entries>, query : string) : <div,exn> string
  fun postings(term : string)
    match index[bucket(term)].find(fn(p) p.fst == term)
      Just(pair) -> pair.snd
      Nothing -> []
  fun weighted(term : string)
    val hits = postings(term)
    val factor = 10000 / (hits.length + 1)
    hits.map(fn(h) Hit(h.doc,h.score * factor))
  fun clause(group : string)
    match group.trim.split(" ")
      Nil -> []
      Cons(first,terms) ->
        terms.foldl(weighted(first),fn(hits,term)
          match term.list
            Cons('-',word) -> merge(Exclude,hits,postings(word.string))
            _ -> merge(Intersect,hits,weighted(term))
        )
  val hits = query.to-lower.split("|").map(clause).foldl([],fn(a,b) merge(Union,a,b))
  val best = ranked(hits,[]).take(5).map(fn(h) h.doc.show ++ ":" ++ h.score.show)
  hits.length.show ++ "[" ++ best.join(",") ++ "]"

pub fun main()
  val index = index-docs(arg(0))
  arg(1).split(";").map(fn(q) search(index,q)).join(";").println
