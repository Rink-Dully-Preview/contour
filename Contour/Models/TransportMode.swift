import Foundation

/// How a trip was travelled. Shared by the app, the widget and the pure engine (no UI imports here).
enum TransportMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case walking, running, cycling, driving, bus, train, subway, airplane, skiing, lift, unknown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .walking: return "Walk"
        case .running: return "Run"
        case .cycling: return "Cycle"
        case .driving: return "Drive"
        case .bus: return "Bus"
        case .train: return "Train"
        case .subway: return "Subway"
        case .airplane: return "Flight"
        case .skiing: return "Ski Run"
        case .lift: return "Lift"
        case .unknown: return "Trip"
        }
    }

    /// Present participle for the live status ("Walking", "On a train").
    var liveTitle: String {
        switch self {
        case .walking: return "Walking"
        case .running: return "Running"
        case .cycling: return "Cycling"
        case .driving: return "Driving"
        case .bus: return "On a bus"
        case .train: return "On a train"
        case .subway: return "On the subway"
        case .airplane: return "Flying"
        case .skiing: return "Skiing"
        case .lift: return "On a lift"
        case .unknown: return "Moving"
        }
    }

    /// SF Symbol name.
    var symbol: String {
        switch self {
        case .walking: return "figure.walk"
        case .running: return "figure.run"
        case .cycling: return "bicycle"
        case .driving: return "car.fill"
        case .bus: return "bus.fill"
        case .train: return "train.side.front.car"
        case .subway: return "tram.fill.tunnel"
        case .airplane: return "airplane"
        case .skiing: return "figure.skiing.downhill"
        case .lift: return "cablecar.fill"
        case .unknown: return "arrow.triangle.turn.up.right.diamond"
        }
    }

    /// Route colour, 0xRRGGBB. Colour encodes transport mode only.
    var colorHex: UInt32 {
        switch self {
        case .walking: return 0xFFFFFF
        case .running: return 0xFDA4AF
        case .cycling: return 0x34D399
        case .driving: return 0xA78BFA
        // Public transport shares a warm family, told apart by shade (and the subway by its dotted line).
        case .train: return 0xF59E0B
        case .subway: return 0xFDE68A
        case .bus: return 0xFB7A3C
        case .airplane: return 0xCBD5E1
        case .skiing: return 0x38BDF8
        case .lift: return 0x94A3B8
        case .unknown: return 0x71717A
        }
    }

    /// Dash pattern for the route line; empty means solid.
    var dash: [Double] {
        switch self {
        case .airplane: return [6, 6]
        case .lift: return [3, 4]
        case .subway: return [1, 5]
        default: return []
        }
    }

    var isTransit: Bool { self == .bus || self == .train || self == .subway }
    var isMotorised: Bool { self == .driving || isTransit || self == .airplane }
    var isSki: Bool { self == .skiing || self == .lift }
    var isHumanPowered: Bool { self == .walking || self == .running || self == .cycling }

    /// Modes a person can pick when fixing a trip.
    static var editable: [TransportMode] {
        [.walking, .running, .cycling, .driving, .bus, .train, .subway, .airplane, .skiing, .lift]
    }

    /// The one-tap strip: the current mode first, then the decoder's ranked alternatives, then everyday modes,
    /// at most `limit` with `.unknown` (shown as "?") always last.
    static func quickPicks(current: TransportMode, candidates: [TransportMode], limit: Int = 6) -> [TransportMode] {
        var out: [TransportMode] = []
        func add(_ m: TransportMode) {
            if m != .unknown && !out.contains(m) && out.count < limit - 1 { out.append(m) }
        }
        add(current)
        candidates.forEach(add)
        let everyday: [TransportMode] = current.isSki
            ? [.skiing, .lift, .walking]
            : [.walking, .train, .cycling, .bus, .driving, .subway, .running]
        everyday.forEach(add)
        out.append(.unknown)
        return out
    }
}
