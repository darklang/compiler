// Parse JSON repository records and apply each quoted-key query group.
function checksum(text) {
  let sum = 0;
  for (const byte of Buffer.from(text)) sum = (sum * 131 + byte) % 1000000007;
  return sum;
}

function project(doc, query) {
  let value = doc, piped = false;
  for (const [i, part] of query.split('"').entries()) {
    if (i % 2) value = piped ? value.map(row => row[part]) : value[part];
    else if (part === "|>" || part === "<|") piped = part === "|>";
    else if (part) throw Error("invalid operator");
  }
  return value;
}

const rows = Array.from({length: Number(process.argv[2])}, (_, i) =>
  `{"id":${i},"name":"repo-${i}","owner":{"login":"user-${i}"}}`);
const doc = JSON.parse(`{"items":[${rows.join(",")}]}`);
const columns = process.argv[3].split(",").map(q => project(doc, q));
console.log(checksum(JSON.stringify(columns.length === 1 ? columns[0] : columns)));
