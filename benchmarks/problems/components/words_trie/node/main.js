// Index generated words in a low-nibble-first trie and query exact counts.
const [count, vocabulary] = process.argv.slice(2).map(Number);
const root = {count: 0, children: []};

function find(word, insert) {
  let node = root;
  for (const byte of Buffer.from(word)) {
    for (const index of [byte & 15, byte >> 4]) {
      if (!node.children[index]) {
        if (!insert) return 0;
        node.children[index] = {count: 0, children: []};
      }
      node = node.children[index];
    }
  }
  if (insert) node.count++;
  return node.count;
}

for (let i = count; i > 0; i--) find("word" + (i * 31 % vocabulary), true);
let hash = 1;
for (let i = vocabulary; i >= 0; i--) {
  hash = (hash * 131 + find("word" + i, false)) % 1000000007;
}
console.log(hash);
