// Reassociate addition trees and fold constants without dropping variables.
function build(depth, value) {
  if (!depth) return value || null;
  return [build(depth - 1, value + 1), build(depth - 1, Math.max(value - 1, 0))];
}

function append(a, b) {
  return Array.isArray(a) ? [a[0], append(a[1], b)] : [a, b];
}

function reassociate(e) {
  return Array.isArray(e) ? append(reassociate(e[0]), reassociate(e[1])) : e;
}

function fold(e) {
  if (!Array.isArray(e)) return e;
  const a = fold(e[0]), b = fold(e[1]);
  if (typeof a === "number") {
    if (typeof b === "number") return a + b;
    if (Array.isArray(b)) {
      if (typeof b[0] === "number") return [a + b[0], b[1]];
      if (typeof b[1] === "number") return [a + b[1], b[0]];
    }
  }
  return [a, b];
}

function evaluate(e) {
  return Array.isArray(e) ? evaluate(e[0]) + evaluate(e[1]) : (e ?? 0);
}

function leaves(e) {
  return Array.isArray(e) ? leaves(e[0]) + leaves(e[1]) : 1;
}

const tree = build(Number(process.argv[2]), 1);
const before = evaluate(tree);
const after = fold(reassociate(tree));
if (evaluate(after) !== before) throw Error("fold changed evaluation");
console.log(before * 1000003 + leaves(after));
