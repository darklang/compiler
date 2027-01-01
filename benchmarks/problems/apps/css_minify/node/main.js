// Shorten CSS values and combine adjacent rules with equal declarations.
function checksum(text) {
  let sum = 0;
  for (const byte of Buffer.from(text)) sum = (sum * 131 + byte) % 1000000007;
  return sum;
}

function parts(text, sep) {
  return text.split(sep).map(x => x.trim()).filter(Boolean);
}

function compact(declaration) {
  let [key, value] = parts(declaration, ":");
  if (key === "color" || key === "background-color") {
    value = value.toLowerCase().replace(/^#(.)\1(.)\2(.)\3$/, "#$1$2$3");
  }
  if (key === "margin" || key === "padding") {
    const sides = value.split(/\s+/).map(s => s === "0px" ? "0" : s);
    if (sides.length === 4 && sides[1] === sides[3]) {
      sides.pop();
      if (sides[0] === sides[2]) {
        sides.pop();
        if (sides[0] === sides[1]) sides.pop();
      }
    }
    value = sides.join(" ");
  }
  return key + ":" + value;
}

const rules = [];
for (const block of parts(process.argv[2], "}")) {
  const [head, body] = block.split("*/").at(-1).split("{");
  const selectors = parts(head, ",").map(s => s.replaceAll(" > ", ">"));
  const declarations = parts(body, ";").map(compact).join(";");
  const last = rules.at(-1);
  if (last?.declarations === declarations) last.selectors.push(...selectors);
  else rules.push({selectors, declarations});
}
const output = rules.map(r => r.selectors.join(",") + "{" + r.declarations + "}").join("");
console.log(rules.length, checksum(output));
