// Parse the point array and accumulate its coordinates by field name.
const pair = '{"x":2.0,"y":0.5,"z":0.25},{"z":-0.5,"x":1.25,"y":3.0}';
const points = Array(Number(process.argv[2])).fill(pair).join(",");
const doc = JSON.parse(`{"coordinates":[${points}]}`);
let sum = 0;
for (const {x, y, z} of doc.coordinates) sum += x + 2 * y + 4 * z;
console.log(Math.trunc(4 * sum));
