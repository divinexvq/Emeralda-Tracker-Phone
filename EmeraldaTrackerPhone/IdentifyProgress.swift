import SwiftUI

enum IdentifyStage: Int, CaseIterable, Equatable, Sendable {
    case identifying
    case sending
    case waiting
    case received
    case processing

    var title: String {
        switch self {
        case .identifying: "Identifying"
        case .sending: "Sending to AI bot"
        case .waiting: "Waiting on results"
        case .received: "Received results"
        case .processing: "Processing"
        }
    }

    /// Typical time for this step. The bar eases toward the cap over this duration, then holds.
    var estimate: TimeInterval {
        switch self {
        case .identifying: 2.0
        case .sending: 5.0
        case .waiting: 35.0
        case .received: 1.5
        case .processing: 8.0
        }
    }

    var cap: Double {
        switch self {
        case .identifying: 0.12
        case .sending: 0.30
        case .waiting: 0.82
        case .received: 0.90
        case .processing: 0.98
        }
    }

    var floor: Double {
        switch self {
        case .identifying: 0
        case .sending: IdentifyStage.identifying.cap
        case .waiting: IdentifyStage.sending.cap
        case .received: IdentifyStage.waiting.cap
        case .processing: IdentifyStage.received.cap
        }
    }

    func progress(elapsed: TimeInterval) -> Double {
        let span = cap - floor
        let t = min(1, max(0, elapsed / max(0.2, estimate)))
        let eased = 1 - pow(1 - t, 2.4)
        let hold = cap - 0.004
        return min(hold, floor + span * eased)
    }
}

struct IdentifyProgressBar: View {
    var stage: IdentifyStage
    var started: Date
    var compact: Bool = false

    var body: some View {
        TimelineView(.periodic(from: started, by: 1.0 / 20.0)) { timeline in
            let value = stage.progress(elapsed: timeline.date.timeIntervalSince(started))
            VStack(alignment: .leading, spacing: compact ? 3 : 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(stage.title)
                        .font(.system(size: compact ? 11 : 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    Text("\(Int((value * 100).rounded()))%")
                        .font(.system(size: compact ? 10 : 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.muted)
                        .monospacedDigit()
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Theme.surface2)
                        Capsule()
                            .fill(Theme.gold)
                            .frame(width: max(4, geo.size.width * value))
                    }
                }
                .frame(height: compact ? 5 : 8)
            }
        }
    }
}
