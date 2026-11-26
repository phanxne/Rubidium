#!/usr/bin/env python3
"""Walk every screen of an app and save a dump per scroll position.

    tour.py appstore [screen ...]     # all screens, or only the named ones

Each screen lands in data/<app>/<screen>/NN.xml (+ .png). A page is scrolled
one screen at a time until the content stops moving, so tall pages are
captured whole. Screens are small functions at the bottom; edit them when a
screen moves.
"""
import hashlib, os, re, sys, time
import xml.etree.ElementTree as ET
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wda

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data")
APP = "appstore"
BUNDLE = {"appstore": "com.apple.AppStore", "rubidium": "com.rubidium.app"}


def tree():
    return ET.fromstring(wda.source().encode())


def frames(root, needle=None):
    for e in root.iter():
        a = e.attrib
        if a.get("visible") != "true" or not a.get("width"):
            continue
        txt = (a.get("name", "") + "|" + a.get("label", ""))
        if needle is None or re.search(needle, txt):
            yield e, float(a["x"]), float(a["y"]), float(a["width"]), float(a["height"])


def tap_find(needle, types=None, nth=0, below=0, onscreen=True):
    root = tree()
    hits = [(e, x, y, w, h) for e, x, y, w, h in frames(root, needle)
            if (types is None or e.tag.replace("XCUIElementType", "") in types)
            and y >= below and (not onscreen or (0 <= x + w / 2 <= 414 and 0 < y + h / 2 < 880))]
    if len(hits) <= nth:
        raise SystemExit(f"nothing matches {needle!r}")
    _, x, y, w, h = hits[nth]
    wda.tap(x + w / 2, y + h / 2)
    time.sleep(2)


def signature(root):
    """Hash of the on-screen content, ignoring scroll bars, so a page that has
    stopped moving gives the same value twice."""
    parts = []
    for e, x, y, w, h in frames(root):
        t = e.tag
        if "Other" in t and "scroll bar" in e.attrib.get("name", ""):
            continue
        if 0 <= x < 414 and 0 <= y < 896:
            parts.append(f"{t}{e.attrib.get('name','')}{x}{y}{w}{h}")
    return hashlib.md5("".join(parts).encode()).hexdigest()


def snap(screen, n, root_xml=None):
    d = os.path.join(ROOT, APP, screen)
    os.makedirs(d, exist_ok=True)
    xml = root_xml or wda.source()
    open(os.path.join(d, f"{n:02d}.xml"), "w").write(xml)
    wda.screenshot(os.path.join(d, f"{n:02d}.png"))
    return xml


def walk(screen, max_steps=16, step=480, top_y=720, x=6):
    """Capture, scroll, capture ... until nothing changes."""
    seen = None
    for n in range(max_steps):
        xml = wda.source()
        sig = signature(ET.fromstring(xml.encode()))
        if sig == seen:
            break
        snap(screen, n, xml)
        seen = sig
        wda.swipe(x, top_y, x, top_y - step, 0.18)
        time.sleep(1.2)
    print(f"{screen}: {n} captures")


def to_top():
    wda.tap(207, 30)          # status bar tap scrolls to top
    time.sleep(1.2)


def tab(i):
    wda.tap([65, 136, 207, 278, 349][i], 844)
    time.sleep(2)


def back():
    wda.swipe(2, 450, 250, 450, 0.25)
    time.sleep(1.5)


def dismiss_sheet():
    wda.swipe(207, 200, 207, 800, 0.3)
    time.sleep(1.5)


# ---- App Store screens -------------------------------------------------

def today():
    tab(0); to_top(); walk("today")

def games():
    tab(1); to_top(); walk("games")

def apps():
    tab(2); to_top(); walk("apps")

def arcade():
    tab(3); to_top(); walk("arcade")

def search_landing():
    tab(4); to_top(); walk("search_landing")


def product_page():
    tab(2); to_top()
    tap_find(r"AppStore\.shelfItemSubComponent\.title", types=("StaticText",), below=300)
    walk("product_page"); back()

def see_all():
    tab(2); to_top()
    tap_find(r"AppStore\.shelf\.header.*hasAction=true", types=("Button",))
    walk("see_all"); back()

def story():
    tab(0); to_top()
    tap_find(r"AppStore\.shelfItem\.(editorialCard|todayCard|story)", types=("Cell",), below=100)
    walk("story")
    wda.tap(380, 60); time.sleep(1.5)

def account_sheet():
    tab(2); to_top()
    tap_find(r"AppStore\.accountButton", types=("Button",))
    walk("account_sheet", max_steps=4); dismiss_sheet()

def search_typed():
    tab(4); to_top()
    tap_find(r"AppStore\.searchField", types=("SearchField",))
    wda.call("POST", f"/session/{wda.session()}/wda/keys", {"value": list("youtube")}); time.sleep(3)
    walk("search_typed", max_steps=5)

def category_page():
    wda.call("POST", f"/session/{wda.session()}/wda/apps/terminate", {"bundleId": BUNDLE[APP]})
    wda.launch(BUNDLE[APP]); time.sleep(3)
    tab(4); to_top()
    tap_find(r"AppStore\.shelfItem\.searchChartsAndCategories", types=("Cell",), below=250, nth=2)
    walk("category_page", max_steps=6); back()


SCREENS = {f.__name__: f for f in (today, games, apps, arcade, search_landing,
                                  product_page, see_all, story, account_sheet, search_typed, category_page)}

if __name__ == "__main__":
    APP = sys.argv[1]
    wda.launch(BUNDLE[APP]); time.sleep(3)
    for name in (sys.argv[2:] or SCREENS):
        SCREENS[name]()
