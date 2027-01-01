// Track local and imported names and report undefined or unused bindings.
const imports = new Map(), locals = new Map(), diagnostics = [];
function unused(scope) {
  for (const [name, binding] of scope) {
    if (!binding.used) diagnostics.push(`${binding.line}:${binding.code}:${name}`);
  }
}

for (const [index, source] of process.argv[2].split("\n").entries()) {
  const line = index + 1;
  const tokens = source.split("#", 1)[0].split(/[(),:+*\s]+/).filter(Boolean);
  if (!tokens.length) continue;
  const first = tokens[0];
  if (first === "from" || first === "import") {
    imports.set(tokens.at(-1), {line, code: "F401"});
  } else if (first === "def") {
    unused(locals);
    locals.clear();
    for (const arg of tokens.slice(2)) locals.set(arg, {line, code: "ARG001"});
  } else {
    const assignment = tokens[1] === "=";
    for (const name of tokens.slice(assignment ? 2 : 1)) {
      if (/^\d+$/.test(name)) continue;
      const binding = locals.get(name) ?? imports.get(name);
      if (binding) binding.used = true;
      else diagnostics.push(`${line}:F821:${name}`);
    }
    if (assignment) locals.set(first, {line, code: "F841"});
  }
}
unused(locals);
unused(imports);
console.log(diagnostics.join(";"));
