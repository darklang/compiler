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
    raise ValueError(f"{directory.name}: no application input defined")
