// Build a dated journal and write its pages in the runner's private directory.
const fs = require("node:fs");

function sample(i) {
  const day = String(i * 17 % 28 + 1).padStart(2, "0");
  return `2026-05-${day}\n# Field notes ${i}: tides & trails\n\n` +
    `We followed the coast for ${i % 11 + 1} km from the café.\n\n` +
    "## At the crossing\nThe tide was < 1 m and the path was clear.\n" +
    "> Leave the gate as you found it.\n";
}

function parse(source) {
  const [date, heading, ...body] = source.split("\n");
  return {date, title: heading.slice(2), body};
}

function escape(text) {
  return text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")
    .replaceAll("'", "&#x27;").replaceAll('"', "&quot;");
}

function block(line) {
  if (line.startsWith("## ")) return `<h2>${escape(line.slice(3))}</h2>\n`;
  if (line.startsWith("> ")) return `<blockquote>${escape(line.slice(2))}</blockquote>\n`;
  return line ? `<p>${escape(line)}</p>\n` : "";
}

function publish(name, title, body) {
  const data = Buffer.from('<!doctype html>\n<html lang="en"><head><meta charset="utf-8">' +
    `<title>${title}</title></head>\n<body><h1>${title}</h1>\n${body}</body></html>\n`);
  fs.writeFileSync(name, data, {flag: "wx"});
  let sum = 0;
  for (const byte of data) sum = (sum * 31 + byte) % 1000000007;
  return sum;
}

const posts = Array.from({length: Number(process.argv[2])}, (_, i) => parse(sample(i + 1)));
const descending = (a,b) => a < b ? 1 : a > b ? -1 : 0;
posts.sort((a,b) => descending(a.date, b.date) || descending(a.title, b.title));
let total = 0;
const links = posts.map((post,i) => {
  const name = `post-${i+1}.html`, title = escape(post.title);
  const date = `<time>${escape(post.date)}</time>`;
  const content = post.body.map(block).join("");
  total += publish(name, title, `${date}\n${content}<a href="index.html">Journal</a>\n`);
  return `<li>${date} <a href="${name}">${title}</a></li>\n`;
});
console.log(total + publish("index.html", "Journal", "<ol>\n" + links.join("") + "</ol>\n"));
