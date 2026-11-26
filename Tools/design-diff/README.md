# design-diff

Measures the App Store and Rubidium the same way, so matching Apple's layout is a number and not an impression.

Both apps are read over WebDriverAgent (`localhost:8100`, iPhone 11, 414x896 pt). The accessibility tree gives every element's frame in points.

```
python3 -I tour.py appstore         # walk every screen, scrolling to the end of each (needs WDA)
python3 -I layout.py appstore       # stitch, measure, write docs/appstore-metrics/ and docs/appstore-metrics.md
python3 -I capture.py appstore     # dump data/appstore/*.xml and screenshots
python3 -I capture.py rubidium     # same for Rubidium
python3 -I diff.py                 # table of Apple vs Rubidium, <-- marks deltas over 1 pt
python3 -I diff.py --baseline      # compare against ../../docs/appstore-metrics.json
python3 -I diff.py --write-baseline  # refresh the committed library from data/appstore
```

`metrics.py` holds the heuristics (lockup icon, title gap, row pitch, chip row, shelf header, card, tab bar). `diff.py` exits 1 when anything is off by more than the tolerance.

Limits
- The App Store reports a Get button as its whole tap area (74 x row height). Only its width and distance from the edge compare to Rubidium's drawn pill.
- Accessibility frames can differ from drawn pixels by a point (an icon's stroke). Treat 1 pt as noise.
- Tours in `capture.py` use fixed tab-bar coordinates and scroll swipes; edit them when a screen moves.
