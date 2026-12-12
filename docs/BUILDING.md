# Building Contour

## On a Mac

1. Install Xcode 16.4 or later and XcodeGen: `brew install xcodegen`.
2. In the repository folder: `xcodegen generate`. This writes `Contour.xcodeproj` (it is not committed).
3. Open `Contour.xcodeproj`. For the **Contour** and **ContourWidgets** targets, open **Signing & Capabilities** and
   pick your team.
4. If Xcode says the bundle identifier is taken, change `CONTOUR_BUNDLE_ID` in `project.yml` (for example
   `com.yourname.contour`) and run `xcodegen generate` again. The widget (`<id>.widgets`) and the App Group
   (`group.<id>`) follow automatically.
5. Connect your iPhone, select it as the run destination and press Run.

A free Apple account can install to your own iPhone (the build expires after seven days). Contour's capabilities
(HealthKit, App Groups, background modes) are all available to free accounts, per Apple's
[supported capabilities table](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)
(checked 2026-12-12), so nothing needs a paid membership.

## Without a Mac

Every push to `main` runs `.github/workflows/ci.yml` on GitHub's macOS runners: it tests the engine, builds the app
for the simulator, captures screenshots of the demo data and uploads `Contour-Xcode-project.zip` (the generated
project, ready to open on any Mac).

## On an iPhone without a Mac (Sideloadly)

CI also builds an unsigned iPhone app, `Contour.ipa` (artifact **Contour-ipa**). On Windows or macOS, install
[Sideloadly](https://sideloadly.io) and the Apple device drivers it asks for, connect the iPhone by USB, drag
`Contour.ipa` into Sideloadly, enter your Apple ID and press Start. Sideloadly signs it with your free account.
On the iPhone, trust your Apple ID under Settings → General → VPN & Device Management, and turn on Settings →
Privacy & Security → Developer Mode. A free account's signature lasts seven days; Sideloadly can refresh it
automatically over Wi-Fi. Signed this way the app has no App Group or HealthKit entitlements, so widgets show no
data and Health can't connect; recording, the map and the Google Timeline import work.

## First run

- Settings → Record timeline, then allow location **Always** when iOS asks (it asks for "While using" first).
- Motion & fitness is requested when recording starts. Photos and Health are optional (Settings → Data sources).
- Settings → Demo data shows synthetic days built from public landmarks; turning it off returns to your own timeline.

## Engine tests

`swift test` builds the pure engine (`Package.swift` points at the Foundation-only files in `Contour/Engine`,
`Contour/Models/TransportMode.swift` and `Contour/Services/ExportFormats.swift`) and runs the tests in `Tests/`.
They run on macOS and Linux.
