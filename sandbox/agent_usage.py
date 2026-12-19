#!/usr/bin/env python3
"""Token usage of one opencode run, from two `opencode stats --all --models --cost --project .` snapshots.

Usage: agent_usage.py BEFORE.txt AFTER.txt MODEL
Prints a Markdown block for the report header. opencode rounds tokens (e.g. 21.6m), so the
difference is approximate (about +-0.1m at million scale).
"""
import re
import sys

ROW = re.compile(r"^(\S+?)…?\s+([\d.]+[kmb]?)\s+(\d+)\s+\$([\d.]+)\s*$")
UNIT = {"": 1, "k": 1e3, "m": 1e6, "b": 1e9}


def parse(path):
    rows = {}
    with open(path) as f:
        for line in f:
            m = ROW.match(line.strip())
            if m:
                tok = m.group(2)
                n = float(tok.rstrip("kmb")) * UNIT[tok[-1] if tok[-1] in "kmb" else ""]
                rows[m.group(1)] = (n, int(m.group(3)), float(m.group(4)))
    return rows


def human(n):
    for unit, f in (("m", 1e6), ("k", 1e3)):
        if n >= f:
            return f"{n / f:.1f}{unit}"
    return str(int(n))


def main(before, after, model):
    b, a = parse(before), parse(after)
    lines = ["## Agent run", "", "| model | tokens (approx.) | steps | cost |", "|---|---:|---:|---:|"]
    for name, (tok, steps, cost) in sorted(a.items()):
        t0, s0, c0 = b.get(name, (0, 0, 0.0))
        if steps - s0 > 0:
            lines.append(f"| `{name}` | {human(tok - t0)} | {steps - s0} | ${cost - c0:.2f} |")
    if len(lines) == 4:
        lines.append(f"| `{model}` | n/a (no usage recorded) | 0 | - |")
    lines += ["", f"Requested model: `{model}`. Source: `opencode stats` before/after the run.", ""]
    print("\n".join(lines))


if __name__ == "__main__":
    main(*sys.argv[1:4])
