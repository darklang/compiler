// Render release notes with inline markup, escaping and tight lists.
function checksum(text) {
  let sum = 0;
  for (const byte of Buffer.from(text)) sum = (sum * 131 + byte) % 1000000007;
  return sum;
}

function inline(text) {
  return text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")
    .replace(/\*\*(.+?)\*\*/g, "<strong>$1</strong>")
    .replace(/`([^`]+)`/g, "<code>$1</code>")
    .replace(/\[(.+?)\]\((.+?)\)/g, '<a href="$2">$1</a>');
}

function render(block) {
  if (block.startsWith("## ")) return "<h2>" + inline(block.slice(3)) + "</h2>\n";
  if (block.startsWith("- ")) {
    const items = block.split("\n").map(line => "<li>" + inline(line.slice(2)) + "</li>\n");
    return "<ul>\n" + items.join("") + "</ul>\n";
  }
  return "<p>" + inline(block) + "</p>\n";
}

const source = Array.from({length: Number(process.argv[2])}, (_, i) =>
  `## Release ${i+1}\n\nRead **changes** & [notes](/docs/${i+1}).\n\n` +
  "- Fix `a < b`\n- Test **build** ✓").join("\n\n");
console.log(checksum(source.split("\n\n").map(render).join("")));
