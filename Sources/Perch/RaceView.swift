import SwiftUI

/// Each plan is a lane. The car is now and the flag is the reset.
struct RaceView: View {
    let lanes: [RaceLane]
    let isOpen: Bool

    var body: some View {
        VStack(spacing: 0) {
            ForEach(lanes) { lane in
                LaneView(lane: lane, isOpen: isOpen).frame(height: NotchModel.laneHeight)
            }
        }
        .padding(.horizontal, NotchModel.margin)
    }
}

private struct LaneView: View {
    let lane: RaceLane
    let isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text(lane.limit.name).fontWeight(.semibold)
                if lane.isStale, lane.outcome != .wasReset {
                    Text("as of \(RaceText.age(of: lane.limit.observedAt))").foregroundStyle(Color.ink.opacity(0.72))
                }
                Spacer(minLength: 8)
                Text(RaceText.summary(lane)).monospacedDigit()
                    .foregroundStyle(isTrouble ? color : Color.ink.opacity(0.85))
                    .contentTransition(.numericText())
            }
            .font(.system(size: 11)).lineLimit(1)
            // Drives to its place each time the panel opens, in step with the panel.
            Animated(value: isOpen || reduceMotion ? 1 : 0) { progress in track(progress) }
                .animation(isOpen ? Motion.race : nil, value: isOpen)
                .frame(height: 16)
        }
        .opacity(lane.isStale ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(lane.limit.name), \(RaceText.summary(lane))")
    }

    private func track(_ progress: CGFloat) -> some View {
        GeometryReader { proxy in
            let car: CGFloat = 16
            let end = proxy.size.width - 20
            let x = car / 2 + (end - car) * lane.car * progress
            let reach = max(x, car / 2 + (end - car / 2) * lane.reach * progress)
            let middle = proxy.size.height / 2
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.ink.opacity(0.2)).frame(width: end, height: 4).offset(y: middle - 2)
                Capsule().fill(color).frame(width: max(0, reach - x), height: 4).offset(x: x, y: middle - 2)
                if case .runsDry = lane.outcome {
                    Capsule().fill(color).frame(width: 2, height: 12).offset(x: reach - 1, y: middle - 6)
                }
                Image(systemName: "flag.checkered").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.ink.opacity(isTrouble ? 0.4 : 0.9))
                    .frame(width: 16, height: 16).offset(x: end + 4, y: middle - 8)
                Logo(agent: lane.limit.agent, size: car)
                    .background(Circle().fill(Color.paper).padding(-2))
                    .offset(x: x - car / 2, y: middle - car / 2)
            }
        }
    }

    private var isTrouble: Bool {
        switch lane.outcome {
        case .empty: true
        case .tooEarly, .wasReset: false
        case .runsDry: true
        case .makesIt: false
        }
    }

    private var color: Color {
        switch lane.outcome {
        case .empty: Color.bad
        case .runsDry: Color.warn
        case .makesIt: lane.limit.agent.tint
        case .tooEarly: Color.ink.opacity(0.45)
        case .wasReset: lane.limit.agent.tint
        }
    }
}

enum RaceText {
    static func summary(_ lane: RaceLane, now: Date = Date()) -> String {
        switch lane.outcome {
        case .tooEarly: "\(lane.left)% left, resets \(moment(lane.limit.resetsAt, now: now))"
        case .makesIt: "\(lane.left)% left, resets \(moment(lane.limit.resetsAt, now: now))"
        case .runsDry(let date): "\(lane.left)% left, dry \(moment(date, now: now)) at this pace"
        case .empty: "Out until \(moment(lane.limit.resetsAt, now: now))"
        case .wasReset: "100% left, reset \(moment(lane.limit.resetsAt, now: now))"
        }
    }

    /// "4:20 PM" today, "Thu 4 PM" this week, "Jan 9" after that.
    static func moment(_ date: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if date.timeIntervalSince(now) < 6 * 86_400 { return date.formatted(.dateTime.weekday(.abbreviated).hour()) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func age(of date: Date, now: Date = Date()) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 60 { return "\(minutes)m ago" }
        return minutes < 1440 ? "\(minutes / 60)h ago" : "\(minutes / 1440)d ago"
    }
}
