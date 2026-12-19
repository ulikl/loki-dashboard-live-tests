#!/usr/bin/env python3
"""Run every panel query of the Loki dashboards in Grafana and report which return data.

Empty queries are diagnosed: are the referenced metrics (Prometheus) or stream labels (Loki)
present at all without filters? Datasource errors name the referenced and available datasource.

Usage: check_dashboards.py [--grafana http://localhost:3000] [--password-file ~/grafana-admin.txt]
                           [--range 30m] [--filter loki] [--json out.json]
Exit codes: 0 ok, 1 no matching dashboards found, 2 Grafana unreachable.
"""
import argparse
import base64
import json
import os
import re
import sys
import threading
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

VAR_RE = re.compile(r"\$\{(\w+)(?::\w+)?\}|\$(\w+)")
BUILTIN = {"__interval", "__rate_interval", "__range", "__interval_ms", "__range_s", "__auto"}


class Grafana:
    """Minimal Grafana API client. GET responses are cached (dashboards, label lookups)."""

    def __init__(self, url, password):
        self.url = url.rstrip("/")
        token = base64.b64encode(f"admin:{password}".encode()).decode()
        self.headers = {"Authorization": f"Basic {token}", "Content-Type": "application/json"}
        self._cache, self._lock = {}, threading.Lock()

    def req(self, path, body=None):
        if body is None:
            with self._lock:
                if path in self._cache:
                    return self._cache[path]
        data = json.dumps(body).encode() if body is not None else None
        r = urllib.request.Request(self.url + path, data=data, headers=self.headers)
        try:
            with urllib.request.urlopen(r, timeout=60) as resp:
                out = json.load(resp)
        except urllib.error.HTTPError as e:
            try:
                out = json.load(e)
            except ValueError:
                out = {"error": f"HTTP {e.code}"}
        if body is None:
            with self._lock:
                self._cache[path] = out
        return out


def add_grafana_args(ap):
    ap.add_argument("--grafana", default="http://localhost:3000")
    ap.add_argument("--password-file", default=os.path.expanduser("~/grafana-admin.txt"))
    ap.add_argument("--filter", default="loki", help="case-insensitive substring of dashboard title")


def connect(args):
    with open(args.password_file) as f:
        return Grafana(args.grafana, f.read().strip())


def load_datasources(g):
    """(uid of the default datasource per type, {uid: datasource})."""
    by_type, by_uid = {}, {}
    for d in g.req("/api/datasources"):
        by_uid[d["uid"]] = d
        if d.get("isDefault") or d["type"] not in by_type:
            by_type[d["type"]] = d["uid"]
    return by_type, by_uid


def substitute(text, values):
    def repl(m):
        name = m.group(1) or m.group(2)
        if name in BUILTIN or name not in values:
            return m.group(0)
        return values[name]
    return VAR_RE.sub(repl, text)


def ds_uid_of(ds, values, default):
    if isinstance(ds, dict):
        ds = ds.get("uid")
    return substitute(ds, values) if ds else default


def resolve_variables(g, dash, ds_by_type):
    """Return {var: value}; datasource vars -> uid, label_values() vars -> regex of values."""
    values = {}
    for v in dash.get("templating", {}).get("list", []):
        name, vtype = v.get("name"), v.get("type")
        if vtype == "datasource":
            values[name] = ds_by_type.get(v.get("query"), "")
        elif vtype in ("custom", "constant", "textbox", "interval"):
            cur = v.get("current", {}).get("value")
            if not cur and vtype == "custom":
                cur = [s.strip() for s in v.get("query", "").split(",") if s.strip()]
            cur = "|".join(cur) if isinstance(cur, list) else str(cur or "")
            values[name] = ".*" if cur == "$__all" else cur
        elif vtype == "query":
            q = v.get("query")
            q = q.get("query", "") if isinstance(q, dict) else (q or "")
            m = re.match(r"\s*label_values\((?:(.*),)?\s*(\w+)\s*\)\s*$", q, re.S)
            found = []
            if m:
                prom = ds_by_type.get("prometheus", "")
                ds_uid = ds_uid_of(v.get("datasource"), values, prom) or prom
                qs = urllib.parse.urlencode({"match[]": substitute(m.group(1), values)} if m.group(1) else {})
                res = g.req(f"/api/datasources/proxy/uid/{ds_uid}/api/v1/label/{m.group(2)}/values?{qs}")
                found = res.get("data") or []
            values[name] = "|".join(found) if found else ".*"
        else:
            values[name] = ".*"
    return values


def iter_panels(panels):
    """Panels, nested panels and legacy `rows[].panels` (rows are dicts with a `panels` key)."""
    for p in panels:
        yield p
        yield from iter_panels(p.get("panels", []))


def iter_targets(g, title_filter, ds_by_type):
    """Yield (dashboard, panel, target, variable values, resolved datasource uid) of visible targets."""
    matches = [d for d in g.req("/api/search?type=dash-db&limit=5000")
               if title_filter.lower() in d["title"].lower()]
    for d in sorted(matches, key=lambda x: x["title"]):
        dash = g.req(f"/api/dashboards/uid/{d['uid']}")["dashboard"]
        values = resolve_variables(g, dash, ds_by_type)
        for p in iter_panels(dash.get("panels", []) + dash.get("rows", [])):
            if p.get("type") == "row" or not p.get("targets"):
                continue
            panel_ds = ds_uid_of(p.get("datasource"), values, ds_by_type.get("prometheus", ""))
            for t in p["targets"]:
                if not t.get("hide"):
                    yield dash, p, t, values, ds_uid_of(t.get("datasource"), values, panel_ds)


PROMQL_WORDS = {"by", "without", "on", "ignoring", "group_left", "group_right", "bool", "and",
                "or", "unless", "offset", "inf", "nan", "atan2", "start", "end"}


def promql_metrics(expr):
    """Metric names referenced by a PromQL expression (best effort, no full parser)."""
    s = re.sub(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', '""', expr)   # string literals
    s = re.sub(r"#[^\n]*", "", s)                                       # comments
    s = re.sub(r"\{[^}]*\}", "", s)                                     # label matchers
    s = re.sub(r"\[[^\]]*\]", "", s)                                    # range/subquery
    s = re.sub(r"\b(by|without|on|ignoring|group_left|group_right)\s*\([^)]*\)", "", s)
    s = re.sub(r"\$\{?\w+\}?", "", s)                                   # leftover variables
    names = []
    for m in re.finditer(r"(?<![\w.:])([A-Za-z_:][\w:]*)\b(?!\s*\()", s):
        n = m.group(1)
        if n.lower() not in PROMQL_WORDS and n not in names:
            names.append(n)
    return names


def logql_labels(expr):
    """Label names used in LogQL stream selectors."""
    names = []
    for sel in re.findall(r"\{([^}]*)\}", expr):
        for n in re.findall(r"([A-Za-z_]\w*)\s*(?:=~|!~|!=|=)", sel):
            if n not in names:
                names.append(n)
    return names


def known_names(g, ds, range_):
    """Unfiltered metric names (Prometheus) or stream label names (Loki); cached by Grafana.req."""
    base = f"/api/datasources/proxy/uid/{ds['uid']}"
    path = "/api/v1/label/__name__/values" if ds["type"] == "prometheus" \
        else f"/loki/api/v1/labels?since={range_}"
    return set(g.req(base + path).get("data") or [])


def diagnose_empty(g, ds, expr, range_):
    """For an empty query: which referenced metrics (or Loki labels) exist without any filter."""
    if ds["type"] == "prometheus":
        refs, kind = promql_metrics(expr), "metric"
    elif ds["type"] == "loki":
        refs, kind = logql_labels(expr), "Loki stream label"
    else:
        return {}, ""
    known = known_names(g, ds, range_)
    missing = [n for n in refs if n not in known]
    present = [n for n in refs if n in known]
    if not refs:
        why = f"no {kind} names found in query"
    elif missing:
        hint = " (recording rule)" if any(":" in n for n in missing) else ""
        why = f"{kind} not found unfiltered{hint}: {', '.join(missing)}"
    else:
        why = f"all {kind}s exist unfiltered ({', '.join(present)}) -> filters/labels exclude them"
    return {"present": present, "missing": missing}, why


def main():
    ap = argparse.ArgumentParser()
    add_grafana_args(ap)
    ap.add_argument("--range", default="30m")
    ap.add_argument("--json", help="write full results to this file")
    ap.add_argument("--workers", type=int, default=8, help="parallel Grafana queries")
    a = ap.parse_args()

    g = connect(a)
    try:
        ds_by_type, ds_by_uid = load_datasources(g)
    except urllib.error.URLError as e:
        print(f"Grafana unreachable at {a.grafana}: {e}", file=sys.stderr)
        return 2

    jobs, dashboards = [], set()
    for dash, p, t, values, uid in iter_targets(g, a.filter, ds_by_type):
        dashboards.add(dash["title"])
        ds_ref = t.get("datasource") or p.get("datasource")
        ds = ds_by_uid.get(uid)
        q = {k: (substitute(v, values) if isinstance(v, str) else v) for k, v in t.items()}
        q.update({"refId": t.get("refId", "A"), "datasource": {"uid": uid},
                  "maxDataPoints": 100, "intervalMs": 60000})
        row = {"dashboard": dash["title"], "panel": p.get("title", ""), "refId": q["refId"],
               "expr": substitute(t.get("expr") or t.get("query") or "", values),
               "datasource_ref": ds_ref, "datasource_uid": uid,
               "datasource_name": ds["name"] if ds else None,
               "datasource_type": ds["type"] if ds else None,
               "series": 0, "error": "", "diagnosis": ""}
        if ds is None:
            ref_type = ds_ref.get("type") if isinstance(ds_ref, dict) else None
            ref_uid = ds_ref.get("uid") if isinstance(ds_ref, dict) else ds_ref
            alt = ds_by_uid.get(ds_by_type.get(ref_type, ""), {})
            row["error"] = (f"Data source not found: uid={uid!r} (dashboard ref uid={ref_uid!r}, "
                            f"type={ref_type!r}); Grafana has {ref_type or '?'} datasource "
                            f"name={alt.get('name')!r} uid={alt.get('uid')!r}")
        jobs.append((row, q, ds))
    if not jobs:
        print(f"No dashboards matching '{a.filter}' found", file=sys.stderr)
        return 1

    def run(job):
        row, q, ds = job
        if ds is None:
            return row
        res = g.req("/api/ds/query", {"queries": [q], "from": f"now-{a.range}", "to": "now"})
        r = (res.get("results") or {}).get(q["refId"], {})
        row["error"] = r.get("error") or res.get("message") or res.get("error") or ""
        row["series"] = sum(1 for fr in r.get("frames", [])
                            if fr.get("data", {}).get("values") and any(fr["data"]["values"]))
        if not row["error"] and not row["series"]:
            refs, row["diagnosis"] = diagnose_empty(g, ds, row["expr"], a.range)
            row.update({f"{k}_refs": v for k, v in refs.items()})
        return row

    with ThreadPoolExecutor(max_workers=a.workers) as pool:
        results = list(pool.map(run, jobs))   # map keeps dashboard/panel order

    def status(r):
        if r["error"]:
            return "ERROR"
        if r["series"]:
            return "OK"
        return "MISS" if r.get("missing_refs") else "EMPTY"

    w = max(len(r["dashboard"]) for r in results)
    for r in results:
        detail = r["error"] or r["diagnosis"]
        print(f"{status(r):5}  {r['dashboard']:<{w}}  {r['panel'][:45]:<45}  {r['refId']:<3} "
              f"{(r['datasource_name'] or '-')[:12]:<12} series={r['series']:<3} {detail[:160]}")
    counts = {k: sum(1 for r in results if status(r) == k) for k in ("OK", "EMPTY", "MISS", "ERROR")}
    print(f"\n{len(dashboards)} dashboards, {len(results)} queries: {counts['OK']} with data, "
          f"{counts['MISS']} empty (metric/label missing), "
          f"{counts['EMPTY']} empty (metrics exist, filtered out), {counts['ERROR']} errors")
    print("Status: OK data | MISS referenced metric/label not found even unfiltered | "
          "EMPTY metrics exist but query returns nothing | ERROR query/datasource error")
    if a.json:
        with open(a.json, "w") as f:
            json.dump(results, f, indent=2)
    return 0


if __name__ == "__main__":
    sys.exit(main())
