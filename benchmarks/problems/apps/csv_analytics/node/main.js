// Parse quoted CSV, join service targets and pivot elapsed times.
function csv(line) {
  const fields = [];
  let quoted = false, field = "";
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (c === '"') {
      if (quoted && line[i+1] === '"') {
        field += c;
        i++;
      } else quoted = !quoted;
    } else if (!quoted && c === ",") {
      fields.push(field);
      field = "";
    } else field += c;
  }
  return [...fields, field];
}

const [lookup, requests] = process.argv[2].split("\n\n");
const services = new Map(), groups = new Map();
for (const line of lookup.split("\n")) {
  const [kind, agency, hours] = csv(line);
  services.set(kind, [agency, Number(hours)]);
}
for (const line of requests.split("\n")) {
  const [, borough, kind, elapsed] = csv(line);
  if (!services.has(kind)) continue;
  const [agency, target] = services.get(kind);
  const key = borough + "/" + agency;
  if (!groups.has(key)) groups.set(key, [0, 0, 0, 0]);
  const totals = groups.get(key);
  if (elapsed === "") totals[0]++;
  else {
    totals[Number(elapsed) <= target ? 1 : 2]++;
    totals[3] += Number(elapsed);
  }
}
console.log([...groups.keys()].sort().map(key => [key, ...groups.get(key)].join(",")).join(";"));
