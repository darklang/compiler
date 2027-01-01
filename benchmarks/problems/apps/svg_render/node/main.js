// Rasterize opaque rectangles and circles at pixel centers in paint order.
function tag(line) {
  const [name, ...words] = line.trim().split(/\s+/);
  const attrs = {};
  for (const word of words) {
    const [key, value] = word.split('="');
    attrs[key] = value.split('"')[0];
  }
  return [name, attrs];
}

function shape(line) {
  const [name, attrs] = tag(line);
  const color = 0x1000000 + parseInt(attrs.fill.slice(1), 16);
  if (name === "<rect") {
    const x = +attrs.x, y = +attrs.y, right = x + Number(attrs.width);
    return {top: y, bottom: y + Number(attrs.height), color, covers: i => x <= i && i < right};
  }
  if (name !== "<circle") throw Error("unsupported shape");
  const cx = +attrs.cx, cy = +attrs.cy, r = +attrs.r;
  function covers(x, y) {
    const dx = 2 * (x - cx) + 1, dy = 2 * (y - cy) + 1;
    return dx * dx + dy * dy <= 4 * r * r;
  }
  return {top: cy - r, bottom: cy + r, color, covers};
}

const [header, ...lines] = process.argv[2].trimEnd().split("\n");
if (lines.pop() !== "</svg>") throw Error("unclosed svg");
const [, {width, height}] = tag(header);
const shapes = lines.reverse().map(shape);
let count = 0, hash = 0;
for (let y = 0; y < height; y++) {
  const active = shapes.filter(s => s.top <= y && y < s.bottom);
  for (let x = 0; x < width; x++) {
    const color = active.find(s => s.covers(x, y))?.color ?? 0;
    if (color) count++;
    hash = (hash * 131 + color) % 1000000007;
  }
}
console.log(count, hash);
