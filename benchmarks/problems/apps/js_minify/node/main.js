// Tokenize flat functions, fold integer products and rename local bindings.
function checksum(text) {
  let sum = 0;
  for (const byte of Buffer.from(text)) sum = (sum * 131 + byte) % 1000000007;
  return sum;
}

const tokens = /\/\/.*|"(?:\\.|[^"\\])*"|\w+|[=*+}]/g;
const names = new Map();
const output = [];
let next = 0;

function bind(name) {
  const short = String.fromCharCode(97 + next++);
  names.set(name, short);
  return short;
}

function expression(words) {
  return words.map(w => names.get(w) ?? w).join("");
}

for (const line of process.argv[2].split("\n")) {
  const words = (line.match(tokens) ?? []).filter(w => !w.startsWith("//"));
  if (!words.length) continue;
  const [op, name, ...args] = words;
  if (op === "function") {
    names.clear();
    next = 0;
    output.push(`function ${name}(${args.map(bind).join(",")}){`);
  } else if (op === "const") {
    const rhs = args.slice(1);
    const [a, operator, b] = rhs;
    if (rhs.length === 3 && operator === "*" && /^\d+$/.test(a) && /^\d+$/.test(b)) {
      names.set(name, String(Number(a) * Number(b)));
    } else {
      const value = expression(rhs);
      output.push(`const ${bind(name)}=${value};`);
    }
  } else if (op === "return") output.push("return " + expression(words.slice(1)));
  else if (op === "}") output.push(op);
  else throw Error("unsupported statement");
}
const result = output.join("");
console.log(Buffer.byteLength(result), checksum(result));
