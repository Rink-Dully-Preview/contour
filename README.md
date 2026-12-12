# Contour

A free, privacy-first iPhone app (SwiftUI, iOS 18+) that records your days on the device: automatic visits and trips,
a transport-mode classifier (walk, run, cycle, drive, bus, train, subway, flight, ski runs and lifts), self-learning
place names, a Fog-of-World exploration layer with % explored per ward, monthly and yearly insights, and Home/Lock
Screen widgets. No account, no backend: SwiftData on the phone, JSON/GPX export to Files or iCloud Drive.

- **Status:** 0.1.0, first build. Engine tested (`swift test`, Linux and macOS); app compiled and screenshotted by CI.
- **Layout:** `Contour/App` (entry, `AppModel`, demo loader) · `Contour/Engine` (`LocationEngine`, `KalmanFilter`,
  `ActivityClassifier`, `PlaceLearner`, segmenter, ski analyzer, fog grid, power policy) · `Contour/Models` (SwiftData)
  · `Contour/Views` · `Contour/Services` (`PhotoMatcher`, `HealthService`, `Exporter`, place naming, fog store) ·
  `ContourWidgets` · `Config` (Info.plist privacy keys, entitlements) · `Tests` (engine unit tests).
- **Build:** `brew install xcodegen && xcodegen generate`, open `Contour.xcodeproj`, choose your team, change
  `CONTOUR_BUNDLE_ID` in `project.yml` if `app.contour.ios` is taken, run on an iPhone. Details: [docs/BUILDING.md](docs/BUILDING.md).
- **Engine tests:** `swift test` (no Xcode needed; also runs on Linux).
- **Try it without moving:** Settings → Demo data shows synthetic days around public landmarks (Shibuya, Shinjuku,
  Yoyogi Park, Roppongi Hills) and a ski day at Happo-one, in a separate in-memory store. Their paths follow real
  streets, the Yamanote line, and Happo-one's lifts and pistes (`scripts/build_demo_routes.py`; geometry
  © OpenStreetMap contributors, ODbL).
- **Privacy:** location, motion, photos and health data never leave the phone. The optional Google Places key is typed
  in Settings and kept in the Keychain; nothing secret is in this repository.
- **Design:** OLED black, #0A0A0C sheets with borderless #121214 cards, round glass map buttons, sliding pills, one
  spring (0.36 s, 0.86 damping); SF Pro for names, SF Mono for every number. Routes are spline-smoothed, drawn as a
  soft glow under a crisp core, coloured by transport mode only. Architecture: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).
