// Rank Boolean queries over weighted title and body postings.
const index = new Map();
for (const [doc, line] of process.argv[2].split("\n").entries()) {
  const [title, body] = line.toLowerCase().split("\t");
  for (const [field, weight] of [[title, 3], [body, 1]]) {
    for (const term of field.split(" ")) {
      if (!index.has(term)) index.set(term, []);
      const hits = index.get(term);
      if (hits.at(-1)?.doc === doc) hits.at(-1).score += weight;
      else hits.push({doc, score: weight});
    }
  }
}

function weighted(term) {
  const hits = index.get(term) ?? [];
  const weight = Math.floor(10000 / (1 + hits.length));
  return hits.map(({doc, score}) => ({doc, score: score * weight}));
}

function merge(a, b, op) {
  const hits = [];
  let i = 0, j = 0;
  while (i < a.length && j < b.length) {
    if (a[i].doc === b[j].doc) {
      if (op !== "exclude") hits.push({doc: a[i].doc, score: a[i].score + b[j].score});
      i++;
      j++;
    } else if (a[i].doc < b[j].doc) {
      if (op !== "intersect") hits.push(a[i]);
      i++;
    } else {
      if (op === "union") hits.push(b[j]);
      j++;
    }
  }
  if (op !== "intersect") hits.push(...a.slice(i));
  if (op === "union") hits.push(...b.slice(j));
  return hits;
}

function search(query) {
  let matches = [];
  for (const clause of query.toLowerCase().split("|")) {
    const [first, ...terms] = clause.trim().split(/\s+/);
    let hits = weighted(first);
    for (const term of terms) {
      hits = term.startsWith("-") ? merge(hits, index.get(term.slice(1)) ?? [], "exclude")
                                  : merge(hits, weighted(term), "intersect");
    }
    matches = merge(matches, hits, "union");
  }
  matches.sort((a,b) => b.score - a.score || a.doc - b.doc);
  const best = matches.slice(0, 5).map(h => h.doc + ":" + h.score);
  return matches.length + "[" + best.join(",") + "]";
}
console.log(process.argv[3].split(";").map(search).join(";"));
