"""Find shortest paths across alternating walls using A* with a binary min-heap."""
import sys
import heapq


def solve(n, closed):
    distance = {0: 0}
    queue = [(2 * (n - 1), 0)]
    while queue:
        score, cell = heapq.heappop(queue)
        y, x = divmod(cell, n)
        cost = score - (2 * (n - 1) - x - y)
        if cell == n * n - 1:
            return cost
        if distance[cell] != cost:
            continue
        for u, v in [(x-1, y), (x+1, y), (x, y-1), (x, y+1)]:
            if not (0 <= u < n and 0 <= v < n):
                continue
            gap = n - 1 if u % 10 == 2 else 0
            if u % 5 == 2 and u < n - 1 and (closed or v != gap):
                continue
            neighbor = v * n + u
            if neighbor not in distance or cost + 1 < distance[neighbor]:
                distance[neighbor] = cost + 1
                heapq.heappush(queue, (cost + 1 + 2 * (n - 1) - u - v, neighbor))
    return "unreachable"


size = int(sys.argv[1])
print(solve(size, False), solve(size, True))
