#!/usr/bin/env python3
"""--note embeds a file's bytes in the executable as an ELF note, and the executable still runs."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import darkc_cache


def notes(image):
    """Each (owner, type, bytes) in the image's SHT_NOTE sections."""
    shoff, = struct.unpack_from("<Q", image, 40)
    shnum, = struct.unpack_from("<H", image, 60)
    found = []
    for i in range(shnum):
        _, typ, _, _, offset, size = struct.unpack_from("<IIQQQQ", image, shoff + i * 64)
        if typ != 7:
            continue
        end = offset + size
        while offset < end:
            namesz, descsz, kind = struct.unpack_from("<III", image, offset)
            name = image[offset + 12:offset + 12 + namesz - 1].decode()
            desc_at = offset + 12 + (namesz + 3) // 4 * 4
            found.append((name, kind, image[desc_at:desc_at + descsz]))
            offset = desc_at + (descsz + 3) // 4 * 4
    return found


def main():
    compiler = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory(prefix="executable-note-") as temporary:
        directory = Path(temporary)
        cache = darkc_cache.flags(compiler)
        note = b"darkc 97241c7\nentry Me.Tools.wc 3fa9c1d2\n"
        (directory / "note").write_bytes(note)
        plain, noted = directory / "plain", directory / "noted"
        for output, extra in ((plain, []), (noted, ["--note", str(directory / "note")])):
            result = subprocess.run([compiler, *cache, "-q", *extra, "-e", "40L + 2L", "-o", str(output)],
                                    capture_output=True, text=True, timeout=300)
            assert result.returncode == 0, result.stdout + result.stderr
        assert notes(noted.read_bytes()) == [("Darklang", 1, note)], notes(noted.read_bytes())
        assert notes(plain.read_bytes()) == [], "no note unless asked"
        for program in (plain, noted):
            ran = subprocess.run([str(program)], capture_output=True, text=True, timeout=10)
            assert (ran.returncode, ran.stdout.strip()) == (0, "42"), (program, ran)
        # A missing input should fail before stdlib preparation or source compilation.
        output = directory / "missing-note"
        missing = subprocess.run(
            [compiler, *cache, "--verbose=json", "--note", str(directory / "absent"),
             "-e", "1L +", "-o", str(output)],
            capture_output=True, text=True, timeout=300)
        assert missing.returncode != 0, missing
        assert "Reading the note failed" in missing.stdout + missing.stderr, missing
        assert "prepare-stdlib" not in missing.stderr, missing
        assert not output.exists()
    print("--note embeds its file as an ELF note, and the executable runs as before")


if __name__ == "__main__":
    main()
