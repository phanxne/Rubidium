#!/usr/bin/env python3
"""Extract component measurements from a WDA accessibility dump.

Same heuristics run over the App Store and Rubidium, so a difference in the
output is a difference in the interface and not in the way it was measured.
Everything is in points on the 414x896 screen.

    metrics.py data/appstore/apps_top.xml
"""
import json, re, sys
import xml.etree.ElementTree as ET

SCREEN_W = 414


class El:
    def __init__(self, e):
        a = e.attrib
        self.type = e.tag.replace("XCUIElementType", "")
        self.name = a.get("name") or ""
        self.label = a.get("label") or ""
        self.x, self.y = float(a.get("x", 0)), float(a.get("y", 0))
        self.w, self.h = float(a.get("width", 0)), float(a.get("height", 0))
        self.visible = a.get("visible") == "true"

    @property
    def maxx(self): return self.x + self.w
    @property
    def maxy(self): return self.y + self.h
    @property
    def text(self): return self.name or self.label


def load(path):
    out = []
    def walk(e):
        el = El(e)
        if el.visible and el.w > 0 and el.h > 0:
            out.append(el)
        for c in e:
            walk(c)
    walk(ET.parse(path).getroot())
    return out


def near(a, b, tol): return abs(a - b) <= tol


def gaps(values):
    values = sorted(values)
    return [round(b - a, 1) for a, b in zip(values, values[1:])]


def extract(els):
    m = {}
    onscreen = [e for e in els if e.x < SCREEN_W and e.maxx > 0]

    # Navigation bar and large title.
    bars = [e for e in els if e.type == "NavigationBar"]
    if bars:
        m["navbar.height"] = bars[0].h
    titles = [e for e in onscreen if e.type == "StaticText" and 38 <= e.h <= 46
              and e.x < 40 and e.y < 130]
    if titles:
        m["largeTitle.x"] = titles[0].x
        m["largeTitle.height"] = titles[0].h

    # Tab bar.
    tabs = [e for e in els if e.type == "TabBar"]
    if tabs:
        m["tabbar.height"] = tabs[0].h
        buttons = sorted([e for e in els if e.type == "Button" and e.y >= tabs[0].y
                          and e.h < 80 and e.w < 100], key=lambda e: e.x)
        if buttons:
            m["tabbar.itemWidth"] = buttons[0].w
            m["tabbar.itemHeight"] = buttons[0].h

    # Category chips: a row of 36-40pt tall buttons or cells inside a scroll view.
    chips = sorted([e for e in els if e.type in ("Button", "Cell")
                    and 34 <= e.h <= 42 and 60 <= e.w <= 260 and e.y < 260
                    and "tabBar" not in e.name and e.type != "TabBar"], key=lambda e: e.x)
    row = [c for c in chips if chips and near(c.y, chips[0].y, 1)] if chips else []
    if len(row) >= 3:
        m["chip.height"] = row[0].h
        m["chip.x"] = row[0].x
        m["chip.gap"] = min(gaps([c.x for c in row]) and
                            [b.x - a.maxx for a, b in zip(row, row[1:])])
        m["chip.y"] = row[0].y

    # Lockup rows: a ~64pt square image with a title to its right.
    icons = [e for e in onscreen if e.type == "Image" and 56 <= e.w <= 72 and near(e.w, e.h, 3)
             and e.x < SCREEN_W - 80]
    lockups = []
    for ic in icons:
        title = next((t for t in els if t.type == "StaticText" and t.x > ic.maxx
                      and t.x - ic.maxx < 24 and ic.y - 4 <= t.y < ic.maxy), None)
        if title:
            lockups.append((ic, title))
    if lockups:
        first = lockups[0][0]
        m["lockup.icon.width"] = first.w
        m["lockup.icon.height"] = first.h
        m["lockup.icon.x"] = first.x
        m["lockup.titleGap"] = round(lockups[0][1].x - first.maxx, 1)
        col = sorted({round(ic.y) for ic, _ in lockups if near(ic.x, first.x, 2)})
        if len(col) > 1:
            m["lockup.rowPitch"] = gaps(col)[0]
        cols = sorted({round(ic.x) for ic, _ in lockups})
        if len(cols) > 1:
            m["lockup.columnPitch"] = gaps(cols)[0]
        # Title and subtitle heights.
        m["lockup.title.height"] = lockups[0][1].h
        subs = [t for t in els if t.type == "StaticText" and near(t.x, lockups[0][1].x, 1)
                and t.y > lockups[0][1].y and t.y < first.maxy + 4 and t is not lockups[0][1]]
        if subs:
            m["lockup.subtitle.height"] = subs[0].h
            m["lockup.title.toSubtitle"] = round(subs[0].y - lockups[0][1].maxy, 1)
        # Action button in the first row.
        btn = [b for b in els if b.type == "Button" and b.x > lockups[0][1].x
               and b.x < SCREEN_W and b.y >= first.y - 8 and b.y < first.maxy
               and (b.name.startswith("AppStore.offerButton") or b.text.lower() in
                    ("get", "open", "install", "update"))]
        if btn:
            b = max(btn, key=lambda b: b.maxx)
            m["offer.width"] = b.w
            m["offer.height"] = b.h
            m["offer.rightMargin"] = round(SCREEN_W - b.maxx, 1)

    # Shelf header: a button spanning part of the width with a chevron or the shelf id.
    heads = [e for e in onscreen if e.type == "Button" and 40 <= e.h <= 60 and e.x < 30
             and ("shelf.header" in e.name or any(
                 c.type == "Image" and c.name == "chevron.right" and e.y <= c.y <= e.maxy
                 and e.x <= c.x <= e.maxx for c in els))]
    if heads:
        h = heads[0]
        m["shelfHeader.height"] = h.h
        m["shelfHeader.x"] = h.x
        below = [e for e in onscreen if e.type == "ScrollView" and e.y > h.y and e.w >= 350]
        if below:
            m["shelfHeader.toContent"] = round(min(below, key=lambda e: e.y).y - h.maxy, 1)

    # Large cards: the widest image or cell in the content area.
    cards = [e for e in onscreen if e.type in ("Cell", "Image") and e.w >= 330 and e.h >= 150
             and e.y > 100]
    if cards:
        c = max(cards, key=lambda e: e.w * e.h)
        m["card.width"] = c.w
        m["card.height"] = c.h
        m["card.x"] = c.x
        m["card.nextX"] = None
        nxt = [e for e in els if e.type == c.type and near(e.y, c.y, 4) and e.x > c.maxx]
        if nxt:
            m["card.gap"] = round(min(nxt, key=lambda e: e.x).x - c.maxx, 1)
    return {k: v for k, v in m.items() if v is not None}


if __name__ == "__main__":
    print(json.dumps(extract(load(sys.argv[1])), indent=2, sort_keys=True))
