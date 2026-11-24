# Rubidium and the App Store, side by side

Both apps were walked through on an iPhone 11 running iOS 27 (screenshots taken through WebDriverAgent on 24 November 2026). The App Store: Today, Games, Apps, Arcade, Search, a product page (YouTube), a "See All" page and the account sheet. Rubidium: Discover, Library, Installed, Settings, Search, an app page, the screenshot viewer and a Settings sub-screen.

Not covered: typed search results in either app, the Get/mod-picker sheet, the signing and install flows, motion and haptics (screenshots can't show them), and anything in light mode.

## What each app is for

| | App Store | Rubidium |
|---|---|---|
| Job | Discover an app and get it. One verb. | Find a build, get it, sign it, install it, keep it alive. A lifecycle. |
| Tone | Editorial and aspirational. Stories, events, art. | Utility with a store front. Lists, status, certificates. |
| Content | One canonical listing per app, curated by Apple. | Hundreds of builds per bundle ID, from repositories nobody curates. |
| Trust | Apple vouches for every listing. | Nothing is vouched for, so the app has to help the user judge. |

This is the main reason the apps should not look identical. The App Store can hide complexity; Rubidium has to show state (which certificate, which build, when it expires) without turning into a settings panel.

## Navigation

- **Tabs.** App Store: Today, Games, Apps, Arcade, Search (five, search last). Rubidium: Discover, Library, Installed, Settings, Search (five, search last). Same shape, and Rubidium's is right. Both use the system floating tab bar.
- **Titles.** Both use large titles. After the last change Rubidium's Discover uses the system large title and toolbar button, as the App Store does on its tabs.
- **Account.** The App Store keeps an account button at the top right of every tab, opening a sheet of account, subscriptions, history and settings. Rubidium puts everything in a Settings tab. Both are valid; the Settings tab suits an app whose settings are the product.
- **Search.** The App Store's Search tab opens with "Suggested" apps and a "Browse" grid of coloured category tiles. Rubidium's Search tab opens with an empty state ("Find an app across every source you have added"). The browse grid is the biggest missing piece.

## Discovery pages

| Element | App Store (Apps tab) | Rubidium (Discover) |
|---|---|---|
| Header | Title and account button on one row. | Title, with the repositories button above it in the bar. |
| Category chips | Round-cornered chips with colour glyphs, scrolling sideways. About 30 of them. | The same idea, SF Symbol glyphs, user-orderable and hideable in Settings. Rubidium's is better here: it can be arranged. |
| Lead | One large editorial card per story, with an eyebrow line, a headline, art and a footer with name and Get. | A card per featured app: the icon over a mesh of its own colours, with the name, category and rating below and Get. Honest, but plain next to editorial art. |
| Rails | Three rows per column, a "Title ›" header, small caption under each name, "In-App Purchases" under Get. | The same layout and the same measurements. Hard to tell apart in structure. |
| Row icon size | 64 pt, continuous corners. | 64 pt, continuous corners. |
| Get button | Blue capsule, bold. | A capsule in each app's own colour (Dynamic Accent). Reads as red or muted pink on dark, lower contrast than Apple's blue. |
| Two-line names | Allowed. | Allowed, since the last change. |

**Where Rubidium is stronger.** Rails by what a build unlocks (Subscription, Premium, Pro). No store has that axis. Chips the user can reorder. A filter menu with saved presets above every list.

**Where it is weaker.** No editorial voice, so every section is a list; no "Browse" tiles; section titles are plain ("Popular Apps") with no one-line subtitle under them as the App Store has ("Play the latest and greatest").

## Product page

The App Store page, top to bottom: back and share; icon, name, subtitle, one action (Get or the cloud); a strip of ratings, age, chart position, developer, size; Events; What's New (version and age); Preview screenshots; a supported-devices line; description with "more"; developer link; Ratings & Reviews (big number, histogram, reviews, Tap to Rate, Write a Review, App Support); then more. On scroll the bar collapses to the app icon and the action button.

Rubidium's page: back and share; icon, name, developer, Get; ratings, chart, developer, size; screenshots; About with "Show more"; What's New; Information (identifier, category, developer, compatibility, source, size, version); then the build chooser.

| | Verdict |
|---|---|
| Header and stat strip | Close match, good. Age rating is missing, which is fine. |
| Screenshots | Matches the App Store's size and corner radius. Tapping one opens a bare full-screen viewer with only "Done" and no page dots. |
| Scroll behaviour | **Missing.** The App Store's bar shows the icon and action once the header scrolls away. Rubidium's page has no persistent Get. |
| Reviews | Not present. Reasonable for a catalogue with no reviews of its own, but the App Store ratings could be shown. |
| Information | More useful than the App Store's own (it names the source). Two defects: "Version" shows a build number (629100) while What's New says 6.25.000; the identifier is long-press selectable, which fights scrolling. |
| About | Ends in a stray "…" with no "more" when the text is cut. |

## Library and Installed

The App Store has no equivalent screens; its closest are "App Updates" and "Apps & Purchase History" inside the account sheet. Rubidium's are real tabs, which is right for what it does.

- **Library** lists "Signed" and "Imported" copies with an Install or Sign pill per row. Rows are 40 pt icons, smaller and lighter than the Discover rows. The two sections repeat the same app, which reads as duplication until you know why. (Unified Install exists to merge them.)
- **Installed** shows a centred empty state. It has no call to action, and it cannot see apps installed by other tools, so a user with a dozen sideloaded apps sees "Nothing installed yet".

## Look and feel

- **Type.** Both use system type at the same sizes: large title, title2 bold section headers, body names, subheadline captions. Rubidium follows Apple closely and loses nothing by it.
- **Colour.** Apple's accent is blue. Rubidium's is red by default, plus per-app colours on Get. That gives Rubidium an identity but reduces legibility of the primary action on dark. Pastel Get labels (YouTube, Calm) are the weakest.
- **Glass.** Both use the system floating tab bar. Content shows through it in both, so text overlapping tab labels is the system's behaviour, not a bug.
- **Spacing.** After the recent changes Rubidium uses the App Store's 20 pt margins and 64 pt icons. Section spacing is a little tighter than Apple's.
- **Empty states.** Rubidium's are plain text with no illustration or action. The App Store rarely shows an empty state, so there is no comparison; the standard is "say what to do next".
- **Pull to refresh.** Back to the system version.

## Focus

The App Store reduces everything to browsing and one button. Rubidium's differentiators are certificates, expiry, signing options and install state. Those are in Settings and the Installed tab, two taps from anywhere, which is the right depth. The weak spot is the first-run path: a user with no repository sees Discover empty and has to find the repositories button in the navigation bar.

## What to do next, in order

1. **Search tab: add Suggested and a Browse grid** of category tiles. Biggest gap, and the App Store's Search page is the clearest pattern to copy.
2. **Product page: sticky bar** with the icon and Get after the header scrolls away.
3. **Fix the small inaccuracies:** the About "…" with no "more", the Version row showing a build number, the screenshot viewer's missing page dots.
4. **Get contrast:** keep the per-app colour for the icon tint but make the Get label meet 4.5:1 on dark, or fall back to the accent when the app's colour is too light or too dull.
5. **Installed empty state and first run:** give both a single next action.
6. **Section subtitles** under Discover's headers.
7. **Library rows** at the Discover size, and merge Signed and Imported rows per app by default.

## Not yet audited

The code audit of the whole app (bugs, accessibility labels, Dynamic Type, iOS 15 availability) was stopped before it finished and should be rerun. The sign and install flows, the Get sheet and typed search results still need a walk-through on the phone.
