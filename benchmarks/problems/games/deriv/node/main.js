// Differentiate x^x repeatedly, simplifying constants as nodes are built.
function combine(op, a, b) {
  const identity = op === "+" ? 0 : 1;
  if (typeof a === "number" && typeof b === "number") return op === "+" ? a + b : a * b;
  if (op === "*" && (a === 0 || b === 0)) return 0;
  if (a === identity) return b;
  if (b === identity) return a;
  if (typeof b === "number") return combine(op, b, a);
  if (b[0] === op && typeof b[1] === "number") {
    if (typeof a === "number") return combine(op, combine(op, a, b[1]), b[2]);
    return combine(op, b[1], combine(op, a, b[2]));
  }
  if (a[0] === op) return combine(op, a[1], combine(op, a[2], b));
  return [op, a, b];
}

const add = (a, b) => combine("+", a, b);
const mul = (a, b) => combine("*", a, b);

function derivative(e) {
  if (typeof e === "number") return 0;
  if (e === "x") return 1;
  const [op, f, g] = e;
  switch (op) {
    case "ln": return mul(derivative(f), ["^", f, -1]);
    case "+": return add(derivative(f), derivative(g));
    case "*": return add(mul(f, derivative(g)), mul(g, derivative(f)));
    case "^": return mul(e, add(mul(mul(g, derivative(f)), ["^", f, -1]),
                                mul(["ln", f], derivative(g))));
  }
}

function count(e) {
  if (!Array.isArray(e)) return 1;
  return count(e[1]) + (e.length === 3 ? count(e[2]) : 0);
}

let expr = ["^", "x", "x"];
for (let i = Number(process.argv[2]); i > 0; i--) expr = derivative(expr);
console.log(count(expr));
