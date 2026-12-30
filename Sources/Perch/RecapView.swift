import SwiftUI

/// Plays back what happened while the user was gone. Logos race along a
/// timeline, and stop where each agent stopped.
struct RecapView: View {
    let recap: Recap
    let isPlaying: Bool
    let onSelect: (Session) -> Void
    let onBack: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let duration = 2.2
    private var lanes: ArraySlice<RecapLane> { recap.lanes.prefix(NotchModel.maxRows) }

    var body: some View {
        Animated(value: isPlaying || reduceMotion ? 1 : 0) { time in
            VStack(spacing: 0) {
                HStack {
                    Button(action: onBack) {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.ink.opacity(0.75))
                            Text(recap.title).font(.system(size: 13, weight: .semibold))
                        }
                        .padding(.vertical, 6).padding(.trailing, 10).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle()).accessibilityLabel("Back to agents")
                    Spacer()
                    Text(recap.start.addingTimeInterval(recap.end.timeIntervalSince(recap.start) * time)
                        .formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(Color.ink.opacity(0.75))
                }
                .padding(.horizontal, NotchModel.margin)
                .frame(height: NotchModel.headerHeight)
                ForEach(lanes) { lane in
                    Button { onSelect(lane.session) } label: { RecapRow(lane: lane, time: time) }
                        .buttonStyle(PressStyle())
                        .disabled(lane.isClosed)
                }
                Text(recap.summary)
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.ink.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, NotchModel.margin)
                    .frame(height: NotchModel.promptHeight)
                    .opacity(min(1, max(0, (time - 0.94) / 0.06)))
            }
        }
        .animation(isPlaying ? .timingCurve(0.35, 0, 0.3, 1, duration: Self.duration).speed(Motion.speed) : nil, value: isPlaying)
    }
}

private extension RecapLane {
    var isClosed: Bool { if case .closed = outcome { true } else { false } }
}

private struct RecapRow: View {
    let lane: RecapLane
    let time: Double

    private var isOver: Bool { time >= lane.finish && lane.outcome != .working || time >= 1 }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(lane.session.project).fontWeight(.semibold)
                if let mac = lane.session.mac { Text(mac).foregroundStyle(Color.ink.opacity(0.72)) }
                if lane.files > 0 {
                    Text(lane.files == 1 ? "1 file edited" : "\(lane.files) files edited").foregroundStyle(Color.ink.opacity(0.72))
                        .opacity(isOver ? 1 : 0)
                }
                Spacer(minLength: 8)
                Text(outcome).foregroundStyle(color)
                    .opacity(isOver ? 1 : 0).offset(y: isOver ? 0 : 4)
            }
            .font(.system(size: 11.5)).lineLimit(1)
            .animation(Motion.swap, value: isOver)
            track.frame(height: 20)
        }
        .padding(.horizontal, NotchModel.margin)
        .frame(height: NotchModel.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(lane.session.agent.name), \(lane.session.project), \(outcome)")
    }

    private var track: some View {
        GeometryReader { proxy in
            let logo: CGFloat = 18
            let width = proxy.size.width - logo
            let middle = proxy.size.height / 2
            let place = { (value: Double) in logo / 2 + width * value }
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.ink.opacity(0.2)).frame(height: 4).offset(y: middle - 2)
                ForEach(Array(lane.spans.enumerated()), id: \.offset) { _, span in
                    let to = min(span.to, time)
                    if to > span.from, span.state != .idle {
                        Capsule().fill(span.state == .needsYou ? Color.warn : lane.session.agent.tint)
                            .frame(width: max(4, place(to) - place(span.from)), height: 4)
                            .offset(x: place(span.from), y: middle - 2)
                    }
                }
                Logo(agent: lane.session.agent, size: logo)
                    .background(Circle().fill(Color.paper).padding(-2))
                    .overlay(alignment: .bottomTrailing) { badge.offset(x: 5, y: 4) }
                    .offset(x: place(min(time, lane.finish)) - logo / 2, y: middle - logo / 2)
            }
        }
    }

    /// Lands on the logo the moment its agent stops.
    @ViewBuilder private var badge: some View {
        if let symbol {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold)).symbolRenderingMode(.palette).foregroundStyle(Color.paper, color)
                .background(Circle().fill(Color.paper).padding(-1))
                .scaleEffect(isOver ? 1 : 0.4).opacity(isOver ? 1 : 0)
                .animation(.spring(response: 0.28, dampingFraction: 0.55).speed(Motion.speed), value: isOver)
        }
    }

    private var symbol: String? {
        switch lane.outcome {
        case .waiting: "exclamationmark.circle.fill"
        case .finished: "checkmark.circle.fill"
        case .closed: "minus.circle.fill"
        case .working: nil
        }
    }

    private var color: Color {
        switch lane.outcome {
        case .waiting: Color.warn
        case .finished: Color.good
        case .closed, .working: Color.ink.opacity(0.7)
        }
    }

    private var outcome: String {
        func at(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
        return switch lane.outcome {
        case .waiting(let date): "Waiting since \(at(date))"
        case .finished(let date): "Finished at \(at(date))"
        case .closed(let date): "Closed at \(at(date))"
        case .working: "Still working"
        }
    }
}
