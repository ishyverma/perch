import SwiftUI

/// Who the message box writes to.
enum Target: Equatable {
    case session(String)
    /// Everyone waiting for something to do.
    case ready
    case new(Agent, folder: String)
}

/// One line to write to any agent from the notch. Sits under the list of agents.
struct Composer: View {
    @ObservedObject var model: NotchModel
    let actions: NotchActions
    @State private var isTyping = false

    /// The same gap around the name and the round button, and corners that follow the box.
    private static let height: CGFloat = 34, gap: CGFloat = 4, radius: CGFloat = 12

    var body: some View {
        HStack(spacing: 8) {
            Button(action: actions.chooseTarget) {
                HStack(spacing: 6) {
                    icon
                    Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle).frame(width: nameWidth, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.ink.opacity(0.6))
                }
                .padding(.leading, 7).padding(.trailing, 8).frame(height: Self.height - 2 * Self.gap)
                .background(Color.ink.opacity(0.12), in: RoundedRectangle(cornerRadius: Self.radius - Self.gap))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle()).accessibilityLabel("Write to \(name)").help("Choose who to write to")
            LineField(text: $model.draft, hint: model.composerNote ?? hint, focus: model.typing, isOn: model.isOpen, onFocus: { isTyping = $0 }, onSubmit: actions.sendDraft)
            // Its place is kept, so the line never changes length while writing.
            ZStack {
                if canStop {
                    round("stop.fill", "Stop \(name)", action: actions.stopTarget)
                } else if !model.draft.isEmpty {
                    round(isBusy ? "clock" : "arrow.up", isBusy ? "Send when \(name) is done" : "Send", action: actions.sendDraft)
                }
            }
            .frame(width: Self.height - 2 * Self.gap, height: Self.height - 2 * Self.gap)
        }
        .padding(Self.gap)
        .frame(height: Self.height)
        .background(Color.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: Self.radius))
        .overlay { RoundedRectangle(cornerRadius: Self.radius).strokeBorder(Color.ink.opacity(isTyping ? 0.35 : 0.12)) }
        // Lines up with the highlight of the rows above, and leaves the limits below some air.
        .padding(.horizontal, NotchModel.margin - 8)
        .padding(.top, 4).padding(.bottom, 8)
    }

    private var nameWidth: CGFloat {
        min(104, ceil((name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width) + 1)
    }

    private func round(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(Color.paper)
                .frame(width: 24, height: 24).background(Color.ink, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(PressStyle()).accessibilityLabel(label).help(label)
    }

    private var session: Session? { model.aimed }
    private var isBusy: Bool { session.map { $0.state == .working || $0.state == .needsYou } ?? false }
    private var canStop: Bool { model.draft.isEmpty && session?.state == .working }

    @ViewBuilder private var icon: some View {
        switch model.aim {
        case .session: if let session { Logo(agent: session.agent, size: 15) }
        case .ready: Image(systemName: "person.2.fill").font(.system(size: 10))
        case .new(let agent, _): Logo(agent: agent, size: 15); Image(systemName: "plus").font(.system(size: 8, weight: .heavy))
        case nil: EmptyView()
        }
    }
    private var name: String {
        switch model.aim {
        case .session: session?.project ?? ""
        case .ready: "All ready (\(model.ready.count))"
        case .new(_, let folder): (folder as NSString).lastPathComponent
        case nil: "Nobody"
        }
    }
    private var hint: String {
        switch model.aim {
        case .session: isBusy ? "Write what comes next" : "Write to \(session?.agent.name ?? "it")"
        case .ready: "Write to everyone who is ready"
        case .new(let agent, _): "Start a new \(agent.name) with this"
        case nil: ""
        }
    }
}
