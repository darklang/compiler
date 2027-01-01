// Insert and probe two deterministic streams in insertion order.
const [capacity, requests] = process.argv.slice(2).map(Number);
const cache = new Map();
const advance = n => (Math.imul(n, 1103515245) + 12345) & 0x7fffffff;

function promote(key) {
  cache.delete(key);
  cache.set(key, key);
  if (cache.size > capacity) cache.delete(cache.keys().next().value);
}

let a = 0, b = 1, hits = 0;
for (let i = 0; i < requests; i++) {
  a = advance(a);
  b = advance(b);
  promote(a % (10 * capacity));
  const key = b % (10 * capacity);
  if (cache.has(key)) {
    hits++;
    promote(key);
  }
}
console.log(hits, requests - hits);
