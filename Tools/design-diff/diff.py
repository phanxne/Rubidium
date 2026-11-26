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

# Not comparable: the App Store reports a Get button as its whole tap area, the
# full height of the row, where Rubidium reports the drawn pill. Shown, not counted.
INFO_ONLY = {"offer.height"}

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
    print(f"\n{bad} metric(s) off by more than {args.tolerance}pt")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
