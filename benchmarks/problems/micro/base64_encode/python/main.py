"""Check one padded Base64 encode against a precomputed vector."""
import sys
import base64

blocks = int(sys.argv[1])
raw = b"Dark!#$%1234" * blocks + b"x"
encoded = b"RGFyayEjJCUxMjM0" * blocks + b"eA=="
if base64.b64encode(raw) != encoded:
    raise ValueError("Base64 encode mismatch")
print(len(raw))
