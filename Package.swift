// swift-tools-version:5.9
// The app's pure engine (no Apple UI frameworks), compiled on its own so it can be unit-tested anywhere,
// including Linux: `swift test`. The iOS app compiles these same files as part of its own target.
import PackageDescription

let package = Package(
    name: "ContourCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "ContourCore", targets: ["ContourCore"])],
    targets: [
        .target(
            name: "ContourCore",
            path: "Contour",
            exclude: ["App", "Views", "Resources"],
            sources: [
                "Engine/Geo.swift",
                "Engine/GoogleTimelineImport.swift",
                "Engine/ImportCoverage.swift",
                "Engine/GoogleTimelineRecords.swift",
                "Engine/GoogleTimelineConverter.swift",
                "Engine/KalmanFilter.swift",
                "Engine/ActivityClassifier.swift",
                "Engine/ModeEvidence.swift",
                "Engine/ModeDecoder.swift",
                "Engine/TimelineSegmenter.swift",
                "Engine/SkiAnalyzer.swift",
                "Engine/PlaceClusterer.swift",
                "Engine/FogGrid.swift",
                "Engine/PowerPolicy.swift",
                "Engine/ItemStats.swift",
                "Engine/Insights.swift",
                "Engine/DemoScenario.swift",
                "Engine/CameraFraming.swift",
                "Engine/ProfileSmoothing.swift",
                "Engine/DemoRoutes.swift",
                "Engine/RouteMemory.swift",
                "Engine/PlaceNames.swift",
                "Engine/RawTrace.swift",
                "Engine/TransitLines.swift",
                "Engine/TransitData.swift",
                "Engine/EstimatedGaps.swift",
                "Engine/InsightsAggregates.swift",
                "Engine/ExploreStats.swift",
                "Engine/PlaceStats.swift",
                "Engine/CalendarActivity.swift",
                "Models/TransportMode.swift",
                "Services/ExportFormats.swift",
            ]
        ),
        .testTarget(name: "ContourCoreTests", dependencies: ["ContourCore"], path: "Tests/ContourCoreTests"),
    ]
)
