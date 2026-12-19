#!/usr/bin/env python3
"""Push sample log lines to Loki so the LogQL panels of the Loki dashboards can be checked.

The test cluster has no log shipper, so Loki only holds the canary's streams. This script reads
every LogQL query of the dashboards from Grafana and, per query, builds one stream whose labels
satisfy the stream selector and whose lines satisfy the line filters (|= |~) and logfmt label
filters (| level="error"). Entries are spread over the last --minutes so rate panels show data.

Usage: push_sample_logs.py [--grafana http://localhost:3000] [--loki http://localhost:3100]
                           [--password-file ~/grafana-admin.txt] [--minutes 10] [--step 15]
                           [--filter loki] [--dry-run]
"""
import argparse
import json
import re
import sys
import time
import urllib.request

try:
    import re._parser as sre        # Python >= 3.11 (re-exports the opcode constants)
except ImportError:
    import sre_parse as sre

from check_dashboards import add_grafana_args, connect, iter_targets, load_datasources, substitute

QSTR = r'"(?:\\.|[^"\\])*"|`[^`]*`'
SELECTOR_RE = re.compile(r"\{((?:\s*\w+\s*(?:=~|!~|!=|=)\s*(?:%s)\s*,?)+)\s*\}" % QSTR)
MATCHER_RE = re.compile(r"(\w+)\s*(=~|!~|!=|=)\s*(%s)" % QSTR)
LINE_FILTER_RE = re.compile(r"(\|=|\|~)\s*(%s)" % QSTR)
FIELD_FILTER_RE = re.compile(r"\|\s*(\w+)\s*(=~|=)\s*(%s)" % QSTR)


def unquote(s):
    if s.startswith("`"):
        return s[1:-1]
    try:
        return json.loads(s)
    except ValueError:
        return s[1:-1]


def _set_char(av):
    """First character of a [...] set; "a" for negated sets (verified later by fullmatch)."""
    if any(o == sre.NEGATE for o, _ in av):
        return "a"
    for o, v in av:
        if o == sre.LITERAL:
            return chr(v)
        if o == sre.RANGE:
            return chr(v[0])
        if o == sre.CATEGORY:
            return {sre.CATEGORY_DIGIT: "0", sre.CATEGORY_SPACE: " "}.get(v, "a")
    return "a"


def _gen(items):
    out = []
    for op, av in items:
        if op == sre.LITERAL:
            out.append(chr(av))
        elif op in (sre.ANY, sre.NOT_LITERAL):
            out.append("b" if op == sre.NOT_LITERAL and av == ord("a") else "a")
        elif op == sre.IN:
            out.append(_set_char(av))
        elif op == sre.BRANCH:
            # prefer an alternative without wildcards: yields realistic values like "loki"
            alts = av[1]
            plain = [a for a in alts if all(o == sre.LITERAL for o, _ in a)]
            out.append(_gen(plain[0] if plain else alts[0]))
        elif op == sre.SUBPATTERN:
            out.append(_gen(av[-1]))
        elif op in (sre.MAX_REPEAT, sre.MIN_REPEAT):
            lo, _, sub = av
            out.append(_gen(sub) * lo)
    return "".join(out)


def sample_for_regex(regex):
    """A string fully matching the RE2-style regex (best effort, verified with re.fullmatch)."""
    try:
        s = _gen(sre.parse(regex))
        return s if re.fullmatch(regex, s) else None
    except (re.error, TypeError, ValueError):
        return None


def build_stream(expr):
    """(labels, line) satisfying the LogQL query, or None if the selector can't be satisfied."""
    m = SELECTOR_RE.search(expr)
    if not m:
        return None
    labels = {}
    for name, op, raw in MATCHER_RE.findall(m.group(1)):
        val = unquote(raw)
        if op == "=":
            v = val
        elif op == "=~":
            v = sample_for_regex(val)
            if v is None:
                return None
        else:
            continue  # negative matchers: simply don't set the label
        if v:
            labels[name] = v  # empty value == label absent in Loki
    if not labels:
        return None

    pipeline = expr[m.end():]
    parts = []
    for op, raw in LINE_FILTER_RE.findall(pipeline):
        val = unquote(raw)
        if op == "|~":
            val = sample_for_regex(val)
            if val is None:
                return None
        parts.append(val)
    text = " ".join(parts)
    fields = {}
    for name, op, raw in FIELD_FILTER_RE.findall(pipeline):
        if name == "__error__" or name in fields or f"{name}=" in text:
            continue
        val = unquote(raw)
        v = val if op == "=" else sample_for_regex(val)
        if v is None:
            return None
        fields[name] = v
    if "level=" not in text and "level" not in fields:
        fields["level"] = "info"
    fields.setdefault("caller", "push_sample_logs.py")
    head = " ".join(f'{k}={json.dumps(v) if " " in v else v}' for k, v in fields.items())
    line = f'ts={{TS}} {head} msg="sample" {text}'.strip()  # {TS} filled per entry
    return labels, line


def main():
    ap = argparse.ArgumentParser()
    add_grafana_args(ap)
    ap.add_argument("--loki", default="http://localhost:3100")
    ap.add_argument("--minutes", type=int, default=10, help="spread entries over the last N minutes")
    ap.add_argument("--step", type=int, default=15, help="seconds between entries of a stream")
    ap.add_argument("--dry-run", action="store_true", help="print streams, push nothing")
    a = ap.parse_args()

    g = connect(a)
    ds_by_type, ds_by_uid = load_datasources(g)
    streams, skipped = {}, []
    for dash, p, t, values, uid in iter_targets(g, a.filter, ds_by_type):
        if ds_by_uid.get(uid, {}).get("type") != "loki":
            continue
        expr = substitute(t.get("expr") or "", values)
        built = build_stream(expr)
        if not built:
            skipped.append(f"{dash['title']} | {p.get('title', '')}: {expr[:100]}")
            continue
        labels, line = built
        streams.setdefault(tuple(sorted(labels.items())), set()).add(line)

    now = time.time_ns()
    step = a.step * 10**9
    n = max(1, a.minutes * 60 // a.step)
    payload = {"streams": []}
    for key, lines in sorted(streams.items()):
        lines = sorted(lines)
        values = []
        for i in range(n):
            ts_ns = now - (n - i) * step
            iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts_ns / 1e9))
            values.append([str(ts_ns), lines[i % len(lines)].replace("{TS}", iso)])
        payload["streams"].append({"stream": dict(key), "values": values})

    for s in payload["streams"]:
        print(f"{json.dumps(s['stream'], sort_keys=True)}  {len(s['values'])} entries  e.g. {s['values'][0][1][:120]}")
    for s in skipped:
        print(f"SKIPPED (selector not satisfiable): {s}")
    if a.dry_run:
        return 0
    req = urllib.request.Request(a.loki.rstrip("/") + "/loki/api/v1/push",
                                 data=json.dumps(payload).encode(),
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        print(f"\npushed {len(payload['streams'])} streams x {n} entries: HTTP {resp.status}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
