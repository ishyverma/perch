import AppKit
import SwiftUI

/// A day or a week of agents, as a picture to share.
struct Wrap: Equatable {
    enum Span: String, CaseIterable { case day = "Today", week = "This week" }

    var span: Span
    var usage: UsageLog.Day
    /// A project's name can be a secret, so it is only shown when asked for.
    var showsProject = false

    var agents: [(agent: Agent, time: Double)] {
        usage.agents.compactMap { name, time in Agent(rawValue: name).map { ($0, time) } }.sorted { ($0.time, $1.agent.name) > ($1.time, $0.agent.name) }
    }
    var time: Double { usage.agents.values.reduce(0, +) }
    var topProject: String? { usage.projects.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
    var isEmpty: Bool { time < 60 }

    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        return minutes < 60 ? "\(minutes)m" : minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }
    static func == (a: Wrap, b: Wrap) -> Bool { (a.span, a.usage, a.showsProject) == (b.span, b.usage, b.showsProject) }
}

/// The picture itself, at 600 by 338 points.
struct WrapPicture: View {
    static let size = CGSize(width: 600, height: 338)
    let wrap: Wrap

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(wrap.span == .day ? "My agents today" : "My agents this week").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(Date().formatted(.dateTime.month(.abbreviated).day())).font(.system(size: 15)).foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 0)
            Text(Wrap.duration(wrap.time)).font(.system(size: 76, weight: .bold, design: .rounded)).tracking(-2)
            Text(detail).font(.system(size: 16)).foregroundStyle(.white.opacity(0.75))
            if wrap.showsProject, let project = wrap.topProject {
                Text("Mostly on \(project)").font(.system(size: 16)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }
            Spacer(minLength: 0)
            bar.padding(.bottom, 14)
            HStack(spacing: 16) {
                ForEach(wrap.agents.prefix(4), id: \.agent) { item in
                    HStack(spacing: 6) {
                        Logo(agent: item.agent, size: 20)
                        Text(Wrap.duration(item.time)).font(.system(size: 14, weight: .medium))
                    }
                }
                Spacer()
                if let bird = Bird.loop(.working).0.first {
                    Image(decorative: bird, scale: 1).interpolation(.none).resizable().frame(width: 36, height: 28)
                }
                Text("Perch").font(.system(size: 16, weight: .semibold))
            }
        }
        .lineLimit(1)
        .padding(30)
        .frame(width: Self.size.width, height: Self.size.height)
        .foregroundStyle(.white)
        .background(Color(white: 0.07))
        .environment(\.colorScheme, .dark)
    }

    private var detail: String {
        func count(_ number: Int, _ word: String) -> String { "\(number) \(word)\(number == 1 ? "" : "s")" }
        return "of agent work, \(count(wrap.usage.files, "file")) changed, \(count(wrap.usage.finished, "task")) finished"
    }

    private var bar: some View {
        GeometryReader { proxy in
            HStack(spacing: 3) {
                let shown = wrap.agents.prefix(4), total = max(1, shown.reduce(0) { $0 + $1.time })
                ForEach(shown, id: \.agent) { item in
                    Capsule().fill(item.agent.tint)
                        .frame(width: max(8, (proxy.size.width - CGFloat(shown.count - 1) * 3) * item.time / total))
                }
            }
        }
        .frame(height: 8)
    }

    @MainActor static func png(_ wrap: Wrap) -> Data? {
        let renderer = ImageRenderer(content: WrapPicture(wrap: wrap))
        renderer.scale = 2
        return renderer.cgImage.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}
