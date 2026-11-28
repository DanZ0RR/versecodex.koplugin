# Verse Codex for KOReader

An offline field guide to Star Citizen ships, ground vehicles, ship and personal weapons,
missiles, armor and ship components, with a picture of each entry, big headline numbers and bars
that compare each entry with similar ones. It runs on any device with KOReader: jailbroken
Kindles, Kobo, PocketBook, Android, and others.

## Install

**With the KOReader App Store plugin** ([appstore.koplugin](https://github.com/omer-faruq/appstore.koplugin)):
search for *Verse Codex* and install.

**By hand:**

1. Download `versecodex.koplugin.zip` from the
   [latest release](https://github.com/DanZ0RR/versecodex.koplugin/releases/latest) and unzip it. You get a folder named `versecodex.koplugin`.
2. Connect the reader by USB and copy that folder into KOReader's `plugins` folder:
   - Kindle: `koreader/plugins/`
   - Kobo: `.adds/koreader/plugins/`
   - PocketBook: `applications/koreader/plugins/`
   - Android: `koreader/plugins/` in the device's storage
3. Restart KOReader.
4. Open it from **Tools (wrench icon) → More tools → Verse Codex**. You can also give it a gesture:
   **Settings → Taps and gestures → Gesture manager**, pick a gesture, **General → Verse Codex**.

## Use

- Tap a category, then an entry. A swipe, the arrows in the footer, a tap on the left or right
  of a page, or the page-turn keys turn pages. About is the ⓘ at the top of Home.
- `<` at the top left goes back a screen; on the home screen it closes Verse Codex. The Back key
  does the same on devices that have one.
- **Guide**: how flight works (master modes, quantum travel, landing, decoupled, scanning, power)
  and every default PC keybind of the current game build, drawn as keycaps.
- **About → Updates → Check** downloads a newer version from this repo (only the changed files)
  and asks to restart KOReader when needed.
- **Sort** a list by any stat, and **Compare** up to three entries side by side (the bars icon
  in an entry's header pins it; the Compare chip on the list opens the table).
- **Where to buy**: a button on anything sold in a shop lists every shop, cheapest first, and
  each shop opens its place in the Atlas.
- **Party haul** and **Split the take** (top of the Trade tab): plan a cargo run for your group
  from your fleet, budget and friends' ships, with each player's share; then split the takings,
  costs and an optional ship-owner cut.
- **Make money**, **Unlocks** and **Op checklists** (top of the Guide tab): ways to earn aUEC for
  your group size, with the ones your fleet can do first; step lists for the Executive Hangar,
  Contested Zone keycards, Wikelo and reputation, with ticks kept; checklists before an op.
- **Emergency** (top right of Home): what to do when you are interdicted, under missile lock,
  lose an engine or power, have a fire, run out of fuel, get hurt or lose your ship, one step at
  a time in big text with the key to press.
- **Loadout**: a ship's default weapons, missiles and systems, each card opening that item.
- **Atlas**: Stanton, Pyro and Nyx with an orbit diagram; every planet, moon, city, station and
  outpost, what you can mine there, and the shops with what they sell and for how much.
- **Trade**: the best trade routes in each system and between systems, every commodity's best
  buy and sell prices per SCU with where to go (each place opens in the Atlas), raw ore prices,
  where each ore is found, and refining methods. Prices are a dated snapshot from UEX players.
- The star in an entry's header saves it; saved entries are under **Saved** on the home screen,
  grouped by kind
  (stored in KOReader's `settings/versecodex/`).
- **My fleet**: the hangar icon on a ship or vehicle page adds it to your fleet, under Saved.
  It totals your ships, cargo and crew seats and pledge value, names the jobs no ship of yours
  covers, and - / + set how many of each you own.

## About

Data: [Star Citizen Wiki](https://starcitizen.tools) (CC BY-SA 4.0, see
[DATA-LICENSE.md](DATA-LICENSE.md)). Commodity prices: [UEX](https://uexcorp.space). Pictures are Cloud Imperium
game art from the wiki. Unofficial fan-made app, not affiliated with or endorsed by Cloud Imperium
Games. Star Citizen® is a trademark of Cloud Imperium Rights LLC.

The same app also runs on the Xteink X4 Pro e-reader; this plugin draws it on KOReader's screen.
