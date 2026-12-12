# Architecture

Everything runs on the phone. SwiftData holds the timeline; a small binary file holds the explored fog cells.

## Data flow

```
CLLocationManager ──► LocationEngine ──► AppModel.handle ──► KalmanFilter2D ──► TimelineRecorder
      ▲   (visits, significant changes,        │ (fused barometric altitude,          │ stores fixes (sparse when still)
      │    wake region)                         │  CoreMotion activity)                │ re-segments the open tail every 45 s
      └──── PowerPolicy ◄── filtered fixes ─────┘                                      ▼
                                                              TimelineSegmenter ─► ActivityClassifier / SkiAnalyzer
                                                                                       │
                       PlaceLearner ◄── closed visits ◄── TimelineItem (SwiftData) ◄───┘
                       PlaceNamer (MapKit POI → reverse geocode; Google Places with the user's own key)
                       PhotoMatcher, HealthService, FogStore, WidgetBridge, Exporter
```

## Adaptive power engine (`PowerPolicy`, `LocationEngine`)

| State | GPS | When |
|---|---|---|
| precision | best for navigation, 5 m filter | moving faster than 9 m/s for 20 s (trains, cars, ski runs) |
| active | best, 8 m filter | moving |
| idle | 100 m accuracy, 40 m filter | within 40 m for 2 minutes |
| sleeping | standard updates off | within 40 m for 6 minutes; woken by a CLVisit departure, a significant change or leaving a 120 m region |

`allowsBackgroundLocationUpdates = true` and `pausesLocationUpdatesAutomatically = false`; iOS relaunches the app in
the background for visit, significant-change and region events, and `AppDelegate` resumes tracking.

## Kalman filter (`KalmanFilter2D`)

Constant-velocity model in local east/north metres, state `[x, y, vx, vy]`. Position noise is the fix's horizontal
accuracy; a Doppler speed and course are fused as a velocity measurement (a zero speed without course counts as "not
moving"). Fixes are gated with a Mahalanobis test (χ² > 16 rejects; four rejections in a row restart the filter).
Fixes more than 20 s apart restart it, because extrapolating a stale velocity is worse than not filtering.

## Visits and trips (`TimelineSegmenter`)

Stays are found with a running centroid (75 m plus half the fix accuracy; 250 m across silent gaps), trimmed to their
first and last slow fix, and kept when they hold at least 4 minutes with 3 minutes standing still. Close stays merge.
Between stays, the decoder labels the whole trip. A long, corroborated silence at a stay boundary can be a separate
subway or flight leg with endpoints and no fixes.

## Transport classifier (`ActivityClassifier`, `ModeDecoder`)

Score roughly 12 s windows by time-weighted Doppler or implied speeds, acceleration and its residual, heading on
55 m chords, straightness, grade, and confidence-weighted CoreMotion. Longer windows supply stop spacing, dwell
and station proximity. Relative sampling cadence distinguishes tunnels from sparse imports. Repeated tunnel gaps
help when station data is missing. Sparse labels carry low confidence.

A duration-constrained Viterbi pass selects the sequence of modes. Mode changes have a cost and each mode has a
minimum leg duration. Vehicle changes generally go through a walk. Train and subway can connect directly. Running
best scores keep the decode linear in the number of windows for a fixed set of modes.

## Ski days (`SkiAnalyzer`)

Altitude (barometric) is smoothed and cut at zig-zag turning points (25 m). Falling legs at ski speed are runs, with
flat ends (queue, lunch) trimmed off; climbing legs are split at flat stretches (walks between lifts) and become lifts
when steep (≥ 12%), straight (≥ 0.85) and steady. Gondola vs chairlift by speed (3.6 m/s). A trip is a ski day when it
has at least two runs, one lift and 100 m of drop.

## Fog of World (`FogGrid`, `FogStore`)

Web Mercator tiles at zoom 19 (about 60 m across in Tokyo); each fix clears cells within 35 m along its path. The map
draws one polygon over the view with merged cleared rectangles as holes. "% explored" groups cells by the district of
their ~500 m parent tile (reverse geocoded slowly), against built-in areas for Tokyo's 23 wards or an estimate (≈).

## Self-learning places (`PlaceClusterer`, `PlaceLearner`)

A closed visit joins the known place whose cluster it falls in (user-named places win ties). Renaming a visit names its
place and relinks other visits in the same cluster, so later visits are named automatically.

## Google Timeline import (`GoogleTimelineParser`, `GoogleTimelineConverter`, `TimelineImporter`)

Reads the phone export from Google Maps (Android `Timeline.json` with `semanticSegments` and `rawSignals`; iPhone
`location-history.json`, a top-level array with `geo:` strings) and Google Takeout (`Records.json`, `Semantic Location
History/YYYY/*.json`), detected by content. Large arrays are scanned element by element, so memory stays near one
record plus the output (200k records parse in under 3 s on Linux). Google's visits and activities define the timeline
where present; raw fixes inside an activity become its path, and stretches covered only by raw fixes go through
`TimelineSegmenter`. A trip's mode fuses Google's label (a prior that weakens as the path gets denser) with
`ActivityClassifier`, and labels that break physics are overruled. `TimelineImporter` saves in batches, skips anything
that overlaps stored items (so a second import adds nothing), links visits to known places, names Home/Work and
Takeout places from Google, and names the rest in the background (at most 300 lookups per import).
