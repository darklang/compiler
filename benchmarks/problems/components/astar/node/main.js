// Find paths through alternating walls using A* and a binary heap.
function solve(n, closed) {
  const goal = n * n - 1;
  const distance = new Map([[0, 0]]);
  const heap = [];
  // Pack the row-major tie breaker into the low part of each priority.
  function push(cell, score) {
    const key = score * n * n + cell;
    let i = heap.length;
    while (i > 0) {
      const parent = Math.floor((i - 1) / 2);
      if (heap[parent] <= key) break;
      heap[i] = heap[parent];
      i = parent;
    }
    heap[i] = key;
  }

  function pop() {
    const first = heap[0], last = heap.pop();
    if (heap.length) {
      let i = 0;
      while (2 * i + 1 < heap.length) {
        let child = 2 * i + 1;
        if (heap[child + 1] < heap[child]) child++;
        if (heap[child] >= last) break;
        heap[i] = heap[child];
        i = child;
      }
      heap[i] = last;
    }
    return first;
  }

  const heuristic = (x, y) => 2 * (n - 1) - x - y;
  push(0, heuristic(0, 0));
  while (heap.length) {
    const key = pop(), cell = key % (n * n);
    const x = cell % n, y = Math.floor(cell / n);
    const cost = Math.floor(key / (n * n)) - heuristic(x, y);
    if (distance.get(cell) !== cost) continue;
    if (cell === goal) return cost;
    for (const [u, v] of [[x-1, y], [x+1, y], [x, y-1], [x, y+1]]) {
      if (u < 0 || v < 0 || u >= n || v >= n) continue;
      const gap = u % 10 === 2 ? n - 1 : 0;
      if (u % 5 === 2 && u < n - 1 && (closed || v !== gap)) continue;
      const next = v * n + u;
      if ((distance.get(next) ?? Infinity) > cost + 1) {
        distance.set(next, cost + 1);
        push(next, cost + 1 + heuristic(u, v));
      }
    }
  }
  return "unreachable";
}

const size = Number(process.argv[2]);
console.log(solve(size, false), solve(size, true));
