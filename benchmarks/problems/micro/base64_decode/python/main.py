"""Check one padded Base64 decode against a precomputed vector."""
import sys
import base64

blocks = int(sys.argv[1])
raw = b"Dark!#$%1234" * blocks + b"x"
encoded = b"RGFyayEjJCUxMjM0" * blocks + b"eA=="
if base64.b64decode(encoded, validate=True) != raw:
    raise ValueError("Base64 decode mismatch")
print(len(raw))
