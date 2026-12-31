"""Check padded Base64 encode against a precomputed vector on every iteration."""
import sys
import base64

blocks, runs = map(int, sys.argv[1:])
raw = b"Dark!#$%1234" * blocks + b"x"
encoded = b"RGFyayEjJCUxMjM0" * blocks + b"eA=="
total = 0
for _ in range(runs):
    if base64.b64encode(raw) != encoded:
        raise ValueError("Base64 encode mismatch")
    total += len(raw)
print(total)
