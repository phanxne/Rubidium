#!/usr/bin/env python3
"""Turn the dumps of one app into a measurement library.

    layout.py appstore      -> docs/appstore-metrics/<screen>.json, summary.json, ../appstore-metrics.md

Per screen: scroll positions are stitched into one page coordinate system, then
every component kind is summarised (sizes, margins, ratios, offsets inside its
parent, gaps to its neighbours). summary.json holds the values that recur across
screens, which are the design system's real constants.
"""
import collections, json, os, re, statistics, sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
DOCS = os.path.join(HERE, "..", "..", "docs")
W, H = 414.0, 896.0


def kind(el):
    """A stable component name: App Store ids carry it, otherwise the element type."""
    n = el["name"]
    m = re.match(r"AppStore\.(shelfItemSubComponent\.[A-Za-z]+|shelfItem\.[A-Za-z]+|shelf\.header|"
                 r"offerButton|tabBar\.[a-z]+|accountButton|searchField)", n)
    if m:
        return m.group(1)
    if el["type"] in ("NavigationBar", "TabBar", "Toolbar", "SearchField", "Keyboard", "Sheet"):
        return el["type"]
    return None


def load(path):
    els = []
    def walk(e, parent):
        a = e.attrib
        el = None
        if a.get("visible") == "true" and float(a.get("width", 0)) > 0 and float(a.get("height", 0)) > 0:
            el = {"type": e.tag.replace("XCUIElementType", ""), "name": a.get("name", ""),
                  "label": a.get("label", ""), "x": float(a["x"]), "y": float(a["y"]),
                  "w": float(a["width"]), "h": float(a["height"]), "parent": parent}
            els.append(el)
        for c in e:
            walk(c, el or parent)
    walk(ET.parse(path).getroot(), None)
    for i, el in enumerate(els):
        el["id"] = i
    return els


def anchor_key(el):
    m = re.search(r"id=([^,\]]+)", el["name"])
    return (kind(el), m.group(1), round(el["x"])) if m and kind(el) else None


def stitch(captures):
    """Offset (page y minus screen y) for each capture, from elements two captures share."""
    offsets = [0.0]
    for prev, cur in zip(captures, captures[1:]):
        pa = {anchor_key(e): e["y"] for e in prev if anchor_key(e)}
        deltas = [pa[k] - e["y"] for e in cur if (k := anchor_key(e)) and k in pa and 0 < e["y"] < H - 90]
        offsets.append(offsets[-1] + (statistics.median(deltas) if deltas else 0.0))
    return offsets


def stats(values):
    values = [round(v, 1) for v in values]
    c = collections.Counter(values)
    return {"min": min(values), "max": max(values), "mode": c.most_common(1)[0][0],
            "distinct": dict(c.most_common(6))}


def analyse(screen_dir):
    files = sorted(f for f in os.listdir(screen_dir) if f.endswith(".xml"))
    caps = [load(os.path.join(screen_dir, f)) for f in files]
    offs = stitch(caps)
    seen, items = set(), []
    for cap, off in zip(caps, offs):
        for el in cap:
            k = kind(el)
            if not k:
                continue
            key = (k, round(el["x"]), round(el["y"] + off), round(el["w"]), round(el["h"]))
            if key in seen:
                continue
            seen.add(key)
            items.append({**el, "kind": k, "py": el["y"] + off})

    out = {"captures": len(caps), "pageHeight": round(max([i["py"] + i["h"] for i in items] or [0]), 1),
           "components": {}, "gaps": {}}

    # Per-kind sizes, margins and ratios. Fixed chrome (bars) is measured once.
    by_kind = collections.defaultdict(list)
    for i in items:
        by_kind[i["kind"]].append(i)
    for k, els in sorted(by_kind.items()):
        first_col = [e for e in els if 0 <= e["x"] < W]
        c = {"count": len(els),
             "width": stats([e["w"] for e in els]), "height": stats([e["h"] for e in els]),
             "aspect": stats([e["w"] / e["h"] for e in els]),
             "widthOfScreen": stats([e["w"] / W for e in els])}
        if first_col:
            c["x"] = stats([e["x"] for e in first_col])
            c["rightMargin"] = stats([W - (e["x"] + e["w"]) for e in first_col if e["x"] + e["w"] <= W + 0.5] or [0])
        out["components"][k] = c

    # Offsets of sub-components inside the cell that contains them.
    cells = [i for i in items if i["kind"].startswith("shelfItem.")]
    subs = [i for i in items if i["kind"].startswith("shelfItemSubComponent.")]
    inside = collections.defaultdict(lambda: collections.defaultdict(list))
    for s in subs:
        host = next((c for c in cells if c["x"] - 1 <= s["x"] and s["x"] + s["w"] <= c["x"] + c["w"] + 1
                     and c["py"] - 1 <= s["py"] and s["py"] + s["h"] <= c["py"] + c["h"] + 1), None)
        if host:
            rec = inside[host["kind"]][s["kind"]]
            rec.append((s["x"] - host["x"], s["py"] - host["py"], s["w"], s["h"],
                        (host["x"] + host["w"]) - (s["x"] + s["w"]), (host["py"] + host["h"]) - (s["py"] + s["h"])))
    out["insideParent"] = {}
    for hk, d in inside.items():
        out["insideParent"][hk] = {}
        for sk, rows in d.items():
            cols = list(zip(*rows))
            out["insideParent"][hk][sk] = {n: stats(list(col)) for n, col in
                                           zip(("dx", "dy", "w", "h", "rightInset", "bottomInset"), cols)}

    # Vertical rhythm: gap between consecutive full-width blocks in page coordinates.
    blocks = sorted([i for i in items if i["kind"] in ("shelf.header",) or
                     (i["kind"].startswith("shelfItem.") and 0 <= i["x"] < W)], key=lambda e: e["py"])
    rows = []
    for b in blocks:
        if rows and abs(b["py"] - rows[-1]["py"]) < 3 and b["kind"] == rows[-1]["kind"]:
            continue
        rows.append(b)
    seq = collections.defaultdict(list)
    for a, b in zip(rows, rows[1:]):
        g = b["py"] - (a["py"] + a["h"])
        if -2 < g < 200:
            seq[f"{a['kind']} -> {b['kind']}"].append(g)
    out["gaps"]["vertical"] = {k: stats(v) | {"n": len(v)} for k, v in seq.items() if len(v) >= 1}

    # Horizontal gap between neighbouring cells in a rail (same page y, same kind).
    hz = collections.defaultdict(list)
    for k in {c["kind"] for c in cells}:
        row = collections.defaultdict(list)
        for c in cells:
            if c["kind"] == k:
                row[round(c["py"])].append(c)
        for line in row.values():
            line.sort(key=lambda e: e["x"])
            hz[k] += [b["x"] - (a["x"] + a["w"]) for a, b in zip(line, line[1:])]
    out["gaps"]["horizontal"] = {k: stats(v) for k, v in hz.items() if v}

    # Row pitch for stacked cells in one column.
    pitch = collections.defaultdict(list)
    for k in {c["kind"] for c in cells}:
        col = collections.defaultdict(list)
        for c in cells:
            if c["kind"] == k:
                col[round(c["x"])].append(c["py"])
        for ys in col.values():
            ys = sorted(set(round(y, 1) for y in ys))
            pitch[k] += [b - a for a, b in zip(ys, ys[1:]) if b - a < 400]
    out["gaps"]["rowPitch"] = {k: stats(v) for k, v in pitch.items() if v}
    return out


def summarise(per_screen):
    """Values that recur across screens, with how many screens agree."""
    tally = collections.defaultdict(collections.Counter)
    for screen, data in per_screen.items():
        for k, c in data["components"].items():
            for field in ("width", "height"):
                tally[f"{k}.{field}"][c[field]["mode"]] += 1
            if "x" in c:
                tally[f"{k}.x"][c["x"]["mode"]] += 1
        for group, table in data["gaps"].items():
            for k, s in table.items():
                tally[f"gap.{group}.{k}"][s["mode"]] += 1
    return {k: {"value": c.most_common(1)[0][0], "screens": sum(c.values()),
                "agreement": round(c.most_common(1)[0][1] / sum(c.values()), 2), "all": dict(c)}
            for k, c in sorted(tally.items())}


def markdown(per_screen, summary):
    lines = ["# App Store measurements", "",
             "Generated by `Tools/design-diff/layout.py` from accessibility dumps taken on an iPhone 11 "
             "(414 x 896 pt). Values are points. `agreement` is the share of screens that use the same value.", "",
             "## Constants that recur", "", "| Measure | Value | Screens | Agreement |", "|---|---:|---:|---:|"]
    for k, s in summary.items():
        if s["screens"] >= 2:
            lines.append(f"| {k} | {s['value']} | {s['screens']} | {s['agreement']} |")
    for screen, d in per_screen.items():
        lines += ["", f"## {screen}", "", f"{d['captures']} captures, page height {d['pageHeight']} pt", "",
                  "| Component | n | width | height | aspect | x | right margin |", "|---|---:|---:|---:|---:|---:|---:|"]
        for k, c in d["components"].items():
            lines.append(f"| {k} | {c['count']} | {c['width']['mode']} | {c['height']['mode']} | "
                         f"{c['aspect']['mode']:.2f} | {c.get('x', {}).get('mode', '')} | "
                         f"{c.get('rightMargin', {}).get('mode', '')} |")
        if d["gaps"]["vertical"]:
            lines += ["", "Vertical gaps", ""]
            lines += [f"- {k}: {s['mode']} (n={s['n']})" for k, s in d["gaps"]["vertical"].items()]
        if d["gaps"]["horizontal"]:
            lines += ["", "Horizontal gaps in rails", ""]
            lines += [f"- {k}: {s['mode']}" for k, s in d["gaps"]["horizontal"].items()]
        if d["gaps"]["rowPitch"]:
            lines += ["", "Row pitch", ""]
            lines += [f"- {k}: {s['mode']}" for k, s in d["gaps"]["rowPitch"].items()]
        if d["insideParent"]:
            lines += ["", "Inside each cell (offset from its edges)", ""]
            for hk, subs in d["insideParent"].items():
                for sk, f in subs.items():
                    lines.append(f"- {hk} / {sk}: dx {f['dx']['mode']}, dy {f['dy']['mode']}, "
                                 f"{f['w']['mode']} x {f['h']['mode']}, right inset {f['rightInset']['mode']}")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    app = sys.argv[1]
    root = os.path.join(HERE, "data", app)
    outdir = os.path.join(DOCS, f"{app}-metrics")
    os.makedirs(outdir, exist_ok=True)
    per = {}
    for screen in sorted(os.listdir(root)):
        d = os.path.join(root, screen)
        if os.path.isdir(d):
            per[screen] = analyse(d)
            json.dump(per[screen], open(os.path.join(outdir, screen + ".json"), "w"), indent=1, sort_keys=True)
    summary = summarise(per)
    json.dump(summary, open(os.path.join(outdir, "summary.json"), "w"), indent=1, sort_keys=True)
    open(os.path.join(DOCS, f"{app}-metrics.md"), "w").write(markdown(per, summary))
    print(f"{len(per)} screens, {len(summary)} recurring measures")
