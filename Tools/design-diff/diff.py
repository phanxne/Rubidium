#!/usr/bin/env python3
"""Compare Rubidium against the App Store measurement library.

    diff.py                      # uses data/appstore and data/rubidium dumps
    diff.py --baseline           # compare against ../../docs/appstore-metrics.json
    diff.py --tolerance 0.5

Exit status is 1 when any metric is off by more than the tolerance, so it can
gate a change. Unmatched metrics are listed, not counted as failures.
"""
import argparse, json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import metrics

HERE = os.path.dirname(os.path.abspath(__file__))
BASELINE = os.path.join(HERE, "..", "..", "docs", "appstore-metrics.json")

# Not comparable by frame. The App Store reports a Get button as its whole tap area,
# and a header's frame does not say where its title is drawn (checked by pixels in
# ink_rhythm instead); the Search bar is the system's. Shown, not counted.
INFO_ONLY = {"offer.height", "shelfHeader.height", "shelfHeader.toContent", "navbar.height"}

# Rubidium screen -> the App Store screen it answers.
PAIRS = {
    "discover_top": "apps_top",
    "discover_scroll1": "apps_scroll1",
    "search": "search",
}


def measure(app, screen):
    path = os.path.join(HERE, "data", app, screen + ".xml")
    return metrics.extract(metrics.load(path)) if os.path.exists(path) else {}


def build_baseline():
    out = {}
    for screen in sorted({s for s in PAIRS.values()}):
        out[screen] = measure("appstore", screen)
    return out


# App Store constant (docs/appstore-metrics/summary.json) -> the Rubidium metric
# that answers it, as measured by metrics.py on the Discover dump.
CONSTANTS = {
    "gap.rowPitch.shelfItem.smallLockup": "lockup.rowPitch",
    "shelfItemSubComponent.artwork.width": "lockup.icon.width",
    "shelfItemSubComponent.title.height": "lockup.title.height",
    "shelfItemSubComponent.subtitle.height": "lockup.subtitle.height",
    "offerButton.width": "offer.width",
    "shelf.header.x": "shelfHeader.x",
    "shelfItem.ribbonBar.height": "chip.height",
    "gap.horizontal.shelfItem.ribbonBar": "chip.gap",
    "shelfItem.editorialCard.width": "card.width",
    "gap.horizontal.shelfItem.editorialCard": "card.gap",
    "TabBar.height": "tabbar.height",
    "NavigationBar.height": "navbar.height",
}


def constants(tolerance):
    path = os.path.join(HERE, "..", "..", "docs", "appstore-metrics", "summary.json")
    if not os.path.exists(path):
        return 0
    summary = json.load(open(path))
    mine = measure("rubidium", "discover_top")
    print("\nApp Store constants (whole-app library) vs Rubidium Discover")
    print(f"  {'apple constant':44} {'apple':>7} {'agree':>6} {'rubidium':>9} {'delta':>7}")
    bad = 0
    for apple_key, my_key in CONSTANTS.items():
        a, r = summary.get(apple_key), mine.get(my_key)
        if apple_key == "shelf.header.height.withSubtitle":
            # Every Rubidium shelf has a subtitle; Apple's with one are 67-68pt.
            a = {"value": 67.5, "agreement": 1.0}
        if not a or r is None:
            continue
        d = round(r - a["value"], 1)
        flag = "  <--" if abs(d) > tolerance else ""
        bad += bool(flag)
        print(f"  {apple_key:44} {a['value']:>7} {a['agreement']:>6} {r:>9} {d:>+7}{flag}")
    return bad


def ink_rhythm(shot):
    """Last icon bottom -> next shelf title's ink top, from the screenshot.

    The App Store's header frames do not say where its title is drawn, so the
    distance that matters is read off the pixels.
    """
    import png
    path = os.path.join(HERE, "data", "rubidium", shot)
    xml, img = path + ".xml", path + ".png"
    if not (os.path.exists(xml) and os.path.exists(img)):
        return None
    im, s = png.read(img), None
    s = im[0] / metrics.SCREEN_W
    icons = sorted([e for e in metrics.load(xml) if e.type == "Image" and 58 <= e.w <= 66
                    and abs(e.w - e.h) <= 3 and e.x == 20 and 0 < e.y < 800], key=lambda e: e.y)
    for a, b in zip(icons, icons[1:]):
        if b.y - a.y > 100:
            bg = png.pixel(im, int(4 * s), int((a.maxy + 2) * s))
            for y in range(int((a.maxy + 4) * s), int(b.y * s)):
                if any(sum(abs(p - q) for p, q in zip(png.pixel(im, x, y), bg)) > 120
                       for x in range(int(20 * s), int(260 * s), 2)):
                    return round(y / s - a.maxy, 1)
    return None


# Measured from the App Store's own screenshots: icon bottom to the next title's ink.
APPLE_ICON_TO_TITLE_INK = 45.5


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tolerance", type=float, default=1.0)
    ap.add_argument("--baseline", action="store_true", help="use the committed library")
    ap.add_argument("--write-baseline", action="store_true")
    args = ap.parse_args()

    if args.write_baseline:
        json.dump(build_baseline(), open(BASELINE, "w"), indent=2, sort_keys=True)
        print("wrote", os.path.normpath(BASELINE))
        return 0

    library = json.load(open(BASELINE)) if args.baseline else build_baseline()
    bad = 0
    for mine, theirs in PAIRS.items():
        a, r = library.get(theirs, {}), measure("rubidium", mine)
        if not r:
            continue
        print(f"\n{mine}  (vs App Store {theirs})")
        print(f"  {'metric':26} {'apple':>8} {'rubidium':>9} {'delta':>7}")
        for key in sorted(set(a) | set(r)):
            if key in a and key in r:
                d = round(r[key] - a[key], 1)
                flag = "  <--" if abs(d) > args.tolerance and key not in INFO_ONLY else ""
                flag = flag or ("  (tap area, ignored)" if key in INFO_ONLY else "")
                bad += flag == '  <--'
                print(f"  {key:26} {a[key]:>8} {r[key]:>9} {d:>+7}{flag}")
            else:
                side = "apple only" if key in a else "rubidium only"
                print(f"  {key:26} {a.get(key, ''):>8} {r.get(key, ''):>9}   ({side})")
    bad += constants(args.tolerance)
    mine = ink_rhythm("discover_scroll1")
    if mine is not None:
        d = round(mine - APPLE_ICON_TO_TITLE_INK, 1)
        flag = "  <--" if abs(d) > args.tolerance else ""
        bad += bool(flag)
        print(f"  {'last icon -> next title ink':44} {APPLE_ICON_TO_TITLE_INK:>7} {'':>6} {mine:>9} {d:>+7}{flag}")
    print(f"\n{bad} metric(s) off by more than {args.tolerance}pt")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
