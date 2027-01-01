"""Build the same single-pass text input for each language, outside Cachegrind."""

import csv
import io
from pathlib import Path


def requests(count: int) -> str:
    """Synthetic 311 records and response targets, with one CSV record per line."""
    services = [
        ("Blocked driveway", "DOT", 24), ("Heating", "HPD", 8),
        ("Noise, street", "NYPD", 4), ('Sign marked "missing"', "DOT", 48),
        ("Litter", "DSNY", 12), ("Water leak", "DEP", 6),
        ("Noise, construction", "DEP", 18), ("Missed collection", "DSNY", 24),
        ("Broken elevator", "HPD", 12), ("Parking", "NYPD", 5),
    ]
    boroughs = ["Bronx", "Brooklyn", "Manhattan", "Queens", "Staten Island"]
    text = io.StringIO()
    writer = csv.writer(text, lineterminator="\n")
    writer.writerows(services)
    writer.writerow([])
    for i in range(count):
        kind, _, target = services[(7 * i + i // 11) % len(services)]
        borough = boroughs[(i * 3 + i // 7) % len(boroughs)]
        # Include unmatched requests, pending ones and exact deadline hits.
        complaint = "Unassigned" if i % 31 == 0 else kind
        hours = "" if i % 9 == 0 else (i * 13 + 7) % (2 * target + 1)
        writer.writerow([100000 + i, borough, complaint, hours])
    return text.getvalue().rstrip("\n")


def stylesheet(count: int) -> str:
    """Generate component styles with neighboring rules that can coalesce."""
    colors = ["#AABBCC", "#BADA55", "#FF0000", "#FFFFFF", "#16324F"]
    rules = []
    for i in range(count):
        variant = i // 2
        component = ["card", "badge", "notice", "toolbar"][variant % 4]
        selector = f".{component}-{variant}"
        if i % 2:
            selector += " > .label, " + selector + ":hover"
        color = colors[variant % len(colors)]
        padding = [0, 4, 8, 12][variant % 4]
        bottom = variant % 3
        rules.append(
            f"/* component {i} */ {selector} {{ color: {color}; "
            f"margin: 0px  {padding}px {bottom}px {padding}px; "
            f"padding: {padding}px {padding}px {padding}px {padding}px; "
            f"background-color: {colors[(variant + 2) % len(colors)]}; "
            f"display: {'grid' if i % 7 == 0 else 'block'}; }}"
        )
    return "\n".join(rules)


def source_tree(count: int) -> str:
    """Pack relative paths and source lines with an out-of-band file separator."""
    files = []
    for i in range(count):
        folder = f"src/group{i % 9}/"
        if i % 3 == 0:
            lines = [
                f"{folder}score{i}.rs", f"// Score a sample from group {i % 9}.",
                f"fn score_{i}(raw: i64) -> i64 {{",
                '    let _tag = "https://local/name/*";',
                "    /* This scale is specific", "       to the input group.",
                f"    */ let scale = {1 + i % 13};", "",
                f"    raw * scale + {i % 17} // offset", "}",
            ]
        elif i % 3 == 1:
            lines = [
                f"{folder}card{i}.js", f"/* Card number {i} */", "",
                f"function card{i}(value) {{", r'    const text = "a \" /* label";',
                "    // Preserve the label.", "    return text + value;",
                "}", "    ", f"export {{ card{i} }};",
            ]
        else:
            lines = [
                f"{folder}metric{i}.py", f"# Convert values for stream {i}.", "",
                f"def metric_{i}(value):", "    label = '#value'",
                f"    adjusted = value + {i % 43}  # calibration",
                "    return label, adjusted",
            ]
        if i % 5 == 0:
            lines.insert(2, "\t")
        if i % 6 == 0:
            lines[1] = "/* Scale the raw value. */"
            lines.insert(-2, "    let raw = raw.max(0); /* clamp negatives */")
        if i % 6 == 1:
            lines.insert(-1, "/* Public rendering helper. */")
        if i % 9 == 2:
            lines.extend(["", f"DEFAULT_{i} = metric_{i}(0)"])
        files.append("\n".join(lines))
    return "\n@@\n".join(files)


def python_module(count: int) -> str:
    """A module of arithmetic functions with used and unused names."""
    lines = ["from math import pi", "import unused_module", "from factors import scale"]
    for i in range(count):
        lines.extend([
            "", f"def metric_{i}(amount, weight, adjustment):",
            f"    # Calibration for group {i % 19}",
            f"    total = amount * weight + {i % 37}",
            "    result = total * scale" if i % 3 else "    result = total * pi",
        ])
        if i % 4 == 0:
            lines.append(f"    scratch = result + {i}")
        if i % 5 == 0:
            lines.append("    offset = missing + result  # undefined global")
        else:
            lines.append(f"    offset = {i % 17}")
        lines.append("    return result + offset" + (" + adjustment" if i % 3 else ""))
    return "\n".join(lines)


def javascript(count: int) -> str:
    """Top-level functions with block-local declarations and literal expressions."""
    functions = []
    for i in range(count):
        lines = [
            f"function format{i}(quantity, price) {{",
            f"  // Compute price for group {i % 11}.",
            f"  const units = {i % 13 + 1} * {i % 9 + 1};",
            "  const subtotal = quantity * units;",
            f"  const cost = subtotal * price + {i % 31};",
            f'  const label = "class {i} // total: ";',
            "  return label + cost;",
            "}",
        ]
        if i % 3 == 0:
            lines[4] = "  const cost = subtotal + price; // flat rate"
        functions.append("\n".join(lines))
    return "\n\n".join(functions)


def svg(count: int) -> str:
    """An opaque, overlapping scene with shapes clipped at all four edges."""
    lines = ['<svg width="128" height="96">']
    for i in range(count):
        x, y = (i * 47 + i // 7) % 142 - 7, (i * 23 + i // 3) % 106 - 5
        color = (0x123456 + i * 0x9E3779) % 0x1000000
        if i % 3:
            shape = f'rect x="{x}" y="{y}" width="{5 + i % 17}" height="{3 + i % 11}"'
        else:
            shape = f'circle cx="{x}" cy="{y}" r="{2 + i % 10}"'
        lines.append(f'<{shape} fill="#{color:06x}"/>')
    lines.append("</svg>")
    return "\n".join(lines)


def application_input(directory: Path, size: int) -> str:
    if type(size) is not int or size < 1:
        raise ValueError(f"{directory.name}: input size must be a positive integer")
    if directory.name == "search_engine":
        documents = (directory / "input.txt").read_text(encoding="utf-8").splitlines()
        if size > len(documents):
            raise ValueError("search_engine: not enough documents")
        return "\n".join(documents[:size])
    if directory.name == "csv_analytics":
        return requests(size)
    if directory.name == "css_minify":
        return stylesheet(size)
    if directory.name == "source_stats":
        return source_tree(size)
    if directory.name == "python_lint":
        return python_module(size)
    if directory.name == "js_minify":
        return javascript(size)
    if directory.name == "svg_render":
        return svg(size)
    raise ValueError(f"{directory.name}: no application input defined")
