// Build a Myers edit path and absorb short equalities between neighboring edits.
function checksum(text) {
  let sum = 0;
  for (const byte of Buffer.from(text)) sum = (sum * 131 + byte) % 1000000007;
  return sum;
}

function diff(a, b) {
  const frontier = new Map([[1, {x: 0, path: null}]]);
  for (let d = 0; d <= a.length + b.length; d++) {
    for (let k = -d; k <= d; k += 2) {
      const insert = k === -d || (k !== d && frontier.get(k-1).x < frontier.get(k+1).x);
      let {x, path} = frontier.get(insert ? k+1 : k-1);
      if (d) {
        if (insert) path = {old: "", fresh: b[x-k-1], path};
        else path = {old: a[x++], fresh: "", path};
      }
      const start = x;
      while (x < a.length && x-k < b.length && a[x] === b[x-k]) x++;
      if (x > start) path = {equal: a.slice(start, x), path};
      if (x === a.length && x-k === b.length) return path;
      frontier.set(k, {x, path});
    }
  }
}

function render(path) {
  const chunks = [];
  for (let edit = path; edit; edit = edit.path) {
    if (edit.equal) {
      chunks.push(edit.equal);
      continue;
    }
    if (typeof chunks.at(-1) !== "object") chunks.push({old: "", fresh: ""});
    const chunk = chunks.at(-1);
    chunk.old = edit.old + chunk.old;
    chunk.fresh = edit.fresh + chunk.fresh;
  }
  const size = c => Math.max(c.old.length, c.fresh.length);
  const clean = [];
  for (const chunk of chunks.reverse()) {
    if (typeof chunk !== "string") {
      while (clean.length >= 2 && clean.at(-1).length <= Math.min(size(chunk), size(clean.at(-2)))) {
        const gap = clean.pop(), prior = clean.pop();
        chunk.old = prior.old + gap + chunk.old;
        chunk.fresh = prior.fresh + gap + chunk.fresh;
      }
    }
    clean.push(chunk);
  }
  return clean.map(c => typeof c === "string" ? c :
    (c.old ? "<del>" + c.old + "</del>" : "") +
    (c.fresh ? "<ins>" + c.fresh + "</ins>" : "")).join("");
}

const n = Number(process.argv[2]);
const before = "Status X.Y\nRemove !!!\nAppend here\n".repeat(n);
const after = "Status A.B\nRemove \nAppend here+++\n".repeat(n);
console.log(checksum(render(diff(before, after))));
