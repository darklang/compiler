// Count code, comment and blank lines while respecting strings and block comments.
function count(lines, python, totals) {
  let block = false;
  for (const line of lines) {
    let code = false, comment = block, quote = "";
    for (let i = 0; i < line.length; i++) {
      const c = line[i];
      if (block) {
        if (line.startsWith("*/", i)) {
          block = false;
          i++;
        }
      } else if (quote) {
        if (c === "\\") i++;
        else if (c === quote) quote = "";
      } else if (line.startsWith(python ? "#" : "//", i)) {
        comment = true;
        break;
      } else if (!python && line.startsWith("/*", i)) {
        comment = block = true;
        i++;
      } else if (c !== " " && c !== "\t") {
        code = true;
        if (c === "'" || c === '"') quote = c;
      }
    }
    totals[code ? 1 : comment ? 2 : 3]++;
  }
}

const groups = new Map();
for (const file of process.argv[2].split("\n@@\n")) {
  const [path, ...lines] = file.split("\n");
  const language = {js: "JavaScript", rs: "Rust", py: "Python"}[path.split(".").at(-1)];
  if (!groups.has(language)) groups.set(language, [0, 0, 0, 0]);
  const totals = groups.get(language);
  totals[0]++;
  count(lines, language === "Python", totals);
}
console.log([...groups.keys()].sort().map(key => [key, ...groups.get(key)].join(",")).join(";"));
