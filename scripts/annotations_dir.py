"""porting/annotations/<upstream path>.tsv: the compiler's decisions for one vendored source file,
one row per item: path<TAB>item<TAB>decision. Decisions and reason tags: docs/porting/upstream-import.md."""
from pathlib import Path

DIR = 'porting/annotations'


def files(root):
    """Each file with the path its rows must carry, in the order the rows sort (by path bytes)."""
    base = Path(root) / DIR
    found = [(str(p.relative_to(base))[:-len('.tsv')], p) for p in base.rglob('*.tsv')]
    return sorted(found, key=lambda f: f[0].encode())


def read_text(root):
    """All rows, files in path order, as one text; fails on a row filed under another path."""
    out = []
    for path, file in files(root):
        for line in file.read_text().splitlines():
            if not line.strip():
                continue
            if line.split('\t')[0] != path:
                raise ValueError(f'{file}: row for {line.split(chr(9))[0]} belongs in {DIR}/{line.split(chr(9))[0]}.tsv')
            out.append(line + '\n')
    return ''.join(out)


def write_text(root, text):
    """Files the rows of text by path; removes the files of paths with no rows left."""
    base = Path(root) / DIR
    by_path = {}
    for line in text.splitlines():
        if line.strip() and not line.startswith('#'):
            by_path.setdefault(line.split('\t')[0], []).append(line + '\n')
    for path, file in files(root):
        if path not in by_path:
            file.unlink()
    for path, lines in by_path.items():
        file = base / (path + '.tsv')
        file.parent.mkdir(parents=True, exist_ok=True)
        if not file.exists() or file.read_text() != ''.join(lines):
            file.write_text(''.join(lines))
    for d in sorted((p for p in base.rglob('*') if p.is_dir()), key=lambda p: len(p.parts), reverse=True):
        if not any(d.iterdir()):
            d.rmdir()
