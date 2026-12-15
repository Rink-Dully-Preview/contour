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
| sleeping | 3 km accuracy, 1 km filter (kept on as a keep-alive) | within 40 m for 6 minutes (15 near a station, or after a ride until the person walks: a held train is reported as "stationary"; never while CoreMotion says "automotive"); woken by moving 60 m (1.5× a vague fix's accuracy), a CLVisit departure, a significant change, leaving a 120 m region or CoreMotion reporting movement |

`allowsBackgroundLocationUpdates = true`, `pausesLocationUpdatesAutomatically = false` and a
`CLBackgroundActivitySession`; a 60 s tick re-evaluates the state, and a paused manager is resumed at once. iOS
relaunches the app in the background for visit, significant-change and region events, and `AppDelegate` resumes
tracking. Standard updates run in every state (sleep only makes them coarse); only turning tracking off stops them.
`CLVisit` arrivals and departures are also written into the tail as fixes, so a stay survives a silence; such a fix
takes the altitude of the nearest stored fix in time, and with none its altitude is unknown
(`GeoSample.hasAltitude`), which elevation stats leave out. The power policy's per-fix "near a station?" asks only
for stations (MapKit's, cached per change, and the bundled network's), never the whole classifier context.

## Kalman filter (`KalmanFilter2D`)

Constant-velocity model in local east/north metres, state `[x, y, vx, vy]`. Position noise is the fix's horizontal
accuracy; a Doppler speed and course are fused as a velocity measurement (a zero speed without course counts as "not
moving"). Fixes are gated with a Mahalanobis test (χ² > 16 rejects; four rejections in a row restart the filter).
Fixes more than 20 s apart restart it, because extrapolating a stale velocity is worse than not filtering. After a
restart the fix keeps its own speed and course (-1 when it had none) until the velocity is known again: a stored 0
means "known to be still" everywhere else. Fixes with coordinates that are not finite or out of range are rejected.

## Visits and trips (`TimelineSegmenter`)

Stays are found with a running centroid and hysteresis: a fix joins within 75 m plus half its accuracy, and a stay
ends only after two fixes 40 m beyond that for 45 s. Stays are trimmed to where the standing settles and kept when
they hold at least 4 minutes with 3 minutes standing still. A fix is standing still when it is slow (0.8 m/s) and
CoreMotion does not say otherwise: a confident walking or automotive hint above 0.3 m/s is movement. A stay also
does not travel: a candidate whose first, middle and last thirds lie in a row more than 60 m apart is slow steady
movement that the centre followed (a stroll through a market, a steep climb, a crawl in a jam), and becomes a trip.
A quiet stretch of 15 minutes or more that moved at most
0.5 m/s is a stay too, so a night indoors stays one visit. Then the clean-up passes: drift between two stays of the
same place without movement evidence merges them (up to 250 m), trips under 25 m or 30 s fold into their neighbours,
and adjacent visits to the same place merge.

A trip never starts before the last fix of the stay it leaves nor ends after the first fix of the next: when fixes
are missing at a boundary, the departure or arrival is estimated (typical speed for the distance) and drawn dashed.
A long silence between stays becomes a silent leg (subway, train or flight when corroborated, otherwise an estimated
connector), never a walk. A silence inside a journey (walk, subway with no signal, walk) is a leg of its own too: it
has no fixes, runs from the last fix before the silence to the first after it, and its length is estimated, so the
hop is not booked to the next leg. A silence nothing explains takes the mode of the ride around it when its speed
allows that (a road tunnel) and is otherwise an estimated "Trip".

A trip's distance is an odometer (`ItemStats.travelled`): speed times time between fixes that carry a speed, the
straight hop across silences. The path through the fixes also measures their jitter. A visit has no distance.

`TimelineRecorder` re-segments only the open tail and closes items ten minutes after they end, always next to a
visit: the trips between two stays are decoded as one stretch and a leg without fixes exists only while the fixes on
both sides of it are in the tail, so a stretch closes whole (`RecorderTail.closable`). `RecorderTail.plan` extends
the last closed visit when the tail starts at the same place, so a stay split by the close is joined again, and
judges a silence across the seam as a single pass would. `TimelineEditor.repairGhosts` folds old ghost trips on
launch.

The open tail can be a whole journey, so each 45 s pass is kept cheap without changing what it stores:
- The recorder's classifier context carries a `ModeDecoder.Cache`. Decoder frames whose inputs cannot have changed
  (the earlier pass's fixes are an exact prefix of this one's, the cadence and silence threshold are the same, and
  the frame's window ended ten minutes before the earlier newest fix) are taken over; a trip piece with exactly the
  same fixes gets its drafts back. Release replay: demo day 3.30 → 0.86 s, a 1.8 h ride 3.14 → 1.09 s
  (`RecorderBenchmarkTests`, opt-in); `DecoderCacheTests` checks every pass equals a fresh decode.
- A pass over exactly what the last quiet pass left (same tail start, closed item, fix count, newest fix, tail rows
  and context) is skipped.
- `AppModel` keeps one classifier context until MapKit stations or remembered routes change, or an hour passes; a
  new context brings a new cache.

Silence thresholds form a ladder (`SegmenterConfig.gapLegMinimumDistance`): 200 m is drawn as an estimated stretch,
250 m at a stay boundary is a leg of its own, 500 m can be a subway or train ride with a mode of its own.

## Debug replay (`RawTrace`, `TraceReplay`)

Settings → Debug exports the raw fixes of a day or a week as JSON (with what the app showed for them) and replays a
day or a trace file the way the live recorder runs, listing ghost trips, split visits, long slow trips and gaps.
`swift test --filter TraceReplayTests` replays every trace in `Tests/Traces/` (git-ignored) or `CONTOUR_TRACES`.

## Transport classifier (`ActivityClassifier`, `ModeDecoder`)

Score roughly 12 s windows by time-weighted Doppler or implied speeds, acceleration and its residual, heading on
55 m chords, straightness, grade, and confidence-weighted CoreMotion. Longer windows supply stop spacing, dwell
and station proximity. Relative sampling cadence distinguishes tunnels from sparse imports. Repeated tunnel gaps
help when station data is missing. Sparse labels carry low confidence.

A duration-constrained Viterbi pass selects the sequence of modes. Mode changes have a cost and each mode has a
minimum leg duration. Vehicle changes generally go through a walk. Train and subway can connect directly. Running
best scores keep the decode linear in the number of windows for a fixed set of modes.

A refine pass checks each leg against physics on its simplified (15 m) path, measured up to the first fix of the
next leg: walking needs a Doppler p85 of at most 3.3 m/s, trains and subways at least 400 m, flights 30 km. An
implausible or unknown leg takes the best plausible mode at low confidence, and every trip keeps its ranked
candidates for the one-tap mode strip. Equal evidence is ranked in a fixed order (the strip's everyday order), so
the same fixes always give the same day.

Route memory (`RouteMemory`, `LearnedRoute`): fixing a trip's mode stores a 12 m signature of its path. Later fixes
within 35 m of a remembered route, at a speed that mode and that leg's own pace allow, get a bounded prior for the
mode (it fades with a 180-day half-life and can be forgotten in Settings); the same leg fixed to another mode counts
against the old one. Undo restores the list. A road is shared, so a remembered road mode only multiplies its own
evidence (at most 2.6 times): it tips a close call and never turns a bicycle or a car into a bus. A track is not
shared, so a remembered train leg may overrule the car and the bus along it (never a bicycle or a runner), less so
when the ride stops between stations. A silence whose two ends are a remembered leg's ends (150 m) is that leg
again.

Transit lines (`TransitNetwork`, `TransitData`, issue #9): a bundled index of Greater Tokyo's rail, subway, monorail
and tram lines (153 lines, 210 KB; OpenStreetMap, built by `scripts/build_transit_index.py`, which folds each line's
local/rapid/express relations into one and drops through services whose track real lines already cover). Fixes along a
line's track add corridor evidence for rail in proportion to how much the ride behaves like a train: the share of its
stops that are at stations, or, without stops, a pace above street traffic. A road beside the track is never enough.
A trip that follows one line is named after it ("Train · Tokyo Metro Ginza Line") when its mode is confident or it
stopped at that line's stations; a silent leg is a train only between two stations of one line, and then follows
its track. Parallel tracks are told apart by the
stations the ride stopped at; when that cannot settle it (shared track), the trip gets no name rather than a guess.

## Route lines (`Geo.smoothPath`)

Fixes are denoised over a speed-scaled distance window (narrower at corners), simplified (Douglas-Peucker), then drawn
as a centripetal Catmull-Rom spline converted to Béziers with handles capped at 0.4 of the shorter neighbouring
segment (no overshoot or loops at hairpins) and resampled evenly. Estimated stretches are drawn dashed.

## Ski days (`SkiAnalyzer`)

Altitude (barometric) is despiked (a fix that leaves both agreeing neighbours faster than 10 m/s and by 30 m takes
the line between them), smoothed and cut at zig-zag turning points (25 m). A fix without a measured speed (imports,
filter restarts) takes distance over time across trustworthy neighbours within 5 s. Falling legs at ski speed are runs, with
flat ends (queue, lunch) trimmed off; climbing legs are split at flat stretches (walks between lifts) and become lifts
when steep (≥ 12%), straight (≥ 0.85) and steady. Gondola vs chairlift by speed (3.6 m/s). A trip is a ski day when it
has at least two runs, one lift and 100 m of drop.

## Fog of World (`FogGrid`, `FogStore`)

Web Mercator tiles at zoom 19 (about 60 m across in Tokyo); each fix clears cells within 35 m along its path, and
each cell keeps the date it was first cleared. The map draws one polygon over the view with merged cleared rectangles
as holes. "% explored" groups cells by the district of their ~500 m parent tile (reverse geocoded slowly), against
built-in areas for Tokyo's 23 wards or an estimate (≈). A district is keyed by country, prefecture and canonical name
(`DistrictKey`, "JP|tokyo|shibuya"), so "Shibuya City" and "渋谷区" are one row and Chiba's Chuo Ward is not
Tokyo's; it shows the spelling most of its tiles use. Tiles named before prefectures were stored are geocoded again,
and cached area estimates moved to district keys (locality file version 2). Explore adds milestones, a daily fact, new cells per day and a
visit/travel heatmap (counts per tile at a zoom that suits the view; tap a tile for its records).

## Self-learning places (`PlaceClusterer`, `PlaceLearner`)

A closed visit joins the known place whose cluster it falls in (looked up by bounding box: only places centred
within 1 km, or wider than 800 m, can reach it). A place the person named reaches at least 150 m
(its radius plus 50 m) and wins over unnamed neighbours, and automatic naming never replaces a person's name.
Renaming a visit names its place and relinks other visits in the same cluster, so later visits are named
automatically. Naming failures (no key, Google errors, no point of interest) are not cached: they go to the naming log
in Settings → Debug and are retried with backoff. The place screen shows photos taken there, notes and visit stats.

## Google Timeline import (`GoogleTimelineParser`, `GoogleTimelineConverter`, `TimelineImporter`)

Reads the phone export from Google Maps (Android `Timeline.json` with `semanticSegments` and `rawSignals`; iPhone
`location-history.json`, a top-level array with `geo:` strings) and Google Takeout (`Records.json`, `Semantic Location
History/YYYY/*.json`), detected by content. Large arrays are scanned element by element, so memory stays near one
record plus the output (200k records parse in under 3 s on Linux). Google's visits and activities define the timeline
where present; raw fixes inside an activity become its path, and stretches covered only by raw fixes go through
`TimelineSegmenter`. A trip's mode fuses Google's label (a prior that weakens as the path gets denser) with
`ActivityClassifier`, and labels that break physics are overruled. `TimelineImporter` saves in batches, skips anything
that overlaps stored items (so a second import adds nothing), links visits to known places, names Home/Work and
Takeout places from Google, and names the rest in the background (at most `AppModel.importNamingLookups`, 300,
lookups per import).
