# Contour

A free, privacy-first iPhone app (SwiftUI, iOS 18+) that records your days on the device: automatic visits and trips,
a transport-mode classifier (walk, run, cycle, drive, bus, train, subway, flight, ski runs and lifts) that learns from
one-tap corrections and names Tokyo rail lines, self-learning place names with photos, notes and visit stats, a
Fog-of-World layer with % explored per ward, badges and a heatmap, monthly and yearly insights, and widgets. No account, no backend: SwiftData on the phone, JSON/GPX export to Files or iCloud Drive, and import from Google Timeline (the phone export from Google Maps, or Takeout's Records.json and Semantic Location History).

- **Status:** 0.1.0 plus issues #1–#9. Engine tested (`swift test`, Linux and macOS); app compiled and screenshotted by CI.
- **Layout:** `Contour/App` (entry, `AppModel`) · `Contour/Engine` (pure engine: segmenter, classifier, power policy,
  places, transit lines, fog, insights) · `Contour/Models` (SwiftData) · `Contour/Views` · `Contour/Services` ·
  `ContourWidgets` · `Config` (privacy keys, entitlements) · `Tests` (engine unit tests).
- **Build:** `brew install xcodegen && xcodegen generate`, open `Contour.xcodeproj`, choose your team, change
  `CONTOUR_BUNDLE_ID` in `project.yml` if `app.contour.ios` is taken, run on an iPhone. Details: [docs/BUILDING.md](docs/BUILDING.md).
- **Engine tests:** `swift test` (no Xcode needed; also runs on Linux): simulated indoor drift, overnight stays, rail
  rides and recorder replays. A real bug: Settings → Debug → Export Raw Samples (JSON), put the file in `Tests/Traces/`
  (git-ignored) and run `swift test --filter TraceReplayTests`.
- **Try it without moving:** Settings → Demo data shows synthetic days around public landmarks (Shibuya, Shinjuku,
  Yoyogi Park, Roppongi Hills) and a ski day at Happo-one, in a separate in-memory store. Their paths follow real
  streets, the Yamanote line, and Happo-one's lifts and pistes (`scripts/build_demo_routes.py`; rail index:
  `scripts/build_transit_index.py`; geometry © OpenStreetMap contributors, ODbL).
- **Privacy:** The timeline is stored on your iPhone. Apple Maps and Apple’s geocoder receive coordinates for naming.
  Adding a Google Places key in Settings (stored in the Keychain) sends stop coordinates to Google. Exports go wherever you send them.
- **Design:** OLED black, #0A0A0C sheets with borderless #121214 cards, round glass map buttons, one spring (0.36 s,
  0.86 damping); Red Hat Display and Red Hat Text with tabular figures (SIL OFL). Routes are spline-smoothed, blue
  when zoomed out and in transport colours from 12 km camera distance in. Architecture: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).
