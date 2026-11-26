#!/usr/bin/env python3
"""Dump accessibility trees for a scripted tour of an app.

    capture.py appstore   -> data/appstore/<screen>.xml (+ .png)
    capture.py rubidium   -> data/rubidium/<screen>.xml (+ .png)

The tours are lists of steps; edit them when a screen moves. Coordinates are
points on the 414x896 iPhone 11 screen.
"""
import os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wda

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data")

# Tab bar centres on iPhone 11 (y ~ 844). App Store: Today, Games, Apps, Arcade, Search.
APPSTORE_TABS = {"today": 65, "games": 136, "apps": 207, "arcade": 278, "search": 349}
RUBIDIUM_TABS = {"discover": 65, "library": 136, "installed": 207, "settings": 278, "search": 349}

TOURS = {
    "appstore": {
        "bundle": "com.apple.AppStore",
        "steps": [
            ("tab", "today"), ("snap", "today"),
            ("tab", "games"), ("snap", "games"),
            ("tab", "apps"), ("snap", "apps_top"),
            ("scroll",), ("snap", "apps_scroll1"),
            ("scroll",), ("snap", "apps_scroll2"),
            ("tab", "search"), ("snap", "search"),
        ],
        "tabs": APPSTORE_TABS,
    },
    "rubidium": {
        "bundle": "com.rubidium.app",
        "steps": [
            ("tab", "discover"), ("snap", "discover_top"),
            ("scroll",), ("snap", "discover_scroll1"),
            ("scroll",), ("snap", "discover_scroll2"),
            ("tab", "library"), ("snap", "library"),
            ("tab", "installed"), ("snap", "installed"),
            ("tab", "settings"), ("snap", "settings"),
            ("tab", "search"), ("snap", "search"),
        ],
        "tabs": RUBIDIUM_TABS,
    },
}


def run(name):
    tour = TOURS[name]
    out = os.path.join(ROOT, name)
    os.makedirs(out, exist_ok=True)
    wda.launch(tour["bundle"])
    time.sleep(3)
    for step in tour["steps"]:
        if step[0] == "tab":
            wda.tap(tour["tabs"][step[1]], 844)
            time.sleep(2)
        elif step[0] == "scroll":
            wda.swipe(207, 650, 207, 250, 0.4)
            time.sleep(1.5)
        elif step[0] == "snap":
            open(os.path.join(out, step[1] + ".xml"), "w").write(wda.source())
            wda.screenshot(os.path.join(out, step[1] + ".png"))
            print("captured", step[1])


if __name__ == "__main__":
    run(sys.argv[1])
