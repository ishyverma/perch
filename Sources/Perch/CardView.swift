import SwiftUI

/// One thing to look at or decide, filling the panel until it is dealt with.
enum Card: Equatable {
    case approval(Approval)
    case finished(Session)
    /// A limit stopped this session, and is full again.
    case resume(Session)
    case wrap(Wrap)
}

struct CardActions {
    var answer: (Approval, Approval.Answer) -> Void = { _, _ in }
    var reply: (Session, String) -> Void = { _, _ in }
    var resume: (Session) -> Void = { _ in }
    var changeWrap: (Wrap) -> Void = { _ in }
    var copyWrap: (Wrap) -> Void = { _ in }
    var saveWrap: (Wrap) -> Void = { _ in }
    var close: () -> Void = {}
}

struct CardView: View {
    let card: Card
    /// More requests behind this one.
    let waiting: Int
    /// What happened to the last thing done here, such as "Copied".
    let note: String?
    let actions: CardActions
    let select: (Session) -> Void
    let onHeight: (CGFloat) -> Void

    var body: some View {
        Group {
            switch card {
            case .approval(let approval):
                Group {
                    if !approval.questions.isEmpty {
                        QuestionCard(approval: approval, answer: actions.answer)
                    } else if let plan = approval.plan {
                        PlanCard(approval: approval, plan: plan, answer: actions.answer)
                    } else {
                        ApprovalCard(approval: approval, waiting: waiting, answer: actions.answer)
                    }
                }
                .id(approval.id)
            case .finished(let session):
                FinishedCard(session: session, note: note, actions: actions, select: select).id(session.id)
            case .resume(let session): resume(session)
            case .wrap(let wrap): WrapCard(wrap: wrap, note: note, actions: actions)
            }
        }
        .padding(.horizontal, NotchModel.margin).padding(.top, 12).padding(.bottom, 16)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
    }

    private func resume(_ session: Session) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(agent: session.agent, title: "\(session.agent.name) is back", detail: session.project)
            Text("Its limit stopped \(session.project) before it was done.").font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.78))
            HStack(spacing: 8) {
                CardButton("Continue") { actions.resume(session) }
                CardButton("Not now", isMain: false, action: actions.close)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Pieces

struct CardTitle: View {
    let agent: Agent
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 10) {
            Logo(agent: agent, size: 24)
            Text(title).font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 8)
            Text(detail).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.72)).truncationMode(.middle)
        }
        .lineLimit(1)
    }
}

struct CardButton: View {
    let title: String
    var isMain = true
    let action: () -> Void
    init(_ title: String, isMain: Bool = true, action: @escaping () -> Void) { (self.title, self.isMain, self.action) = (title, isMain, action) }

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(isMain ? Color.paper : Color.ink)
                .padding(.horizontal, 14).frame(height: 28).background(Color.ink.opacity(isMain ? 1 : 0.16), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

/// As tall as its text, up to a limit, and scrolls past that.
struct Scroll<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 20

    var body: some View {
        ScrollView(.vertical) {
            content.frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollIndicators(height > limit ? .visible : .never)
        .frame(height: min(height, limit))
    }
}

// MARK: - Approval

private struct ApprovalCard: View {
    let approval: Approval
    let waiting: Int
    let answer: (Approval, Approval.Answer) -> Void
    /// The card can arrive right under a click meant for something else.
    @State private var isReady = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(agent: .claude, title: approval.title, detail: approval.project)
            if let reason = approval.reason {
                Text("Claude says: \(reason)").font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.78)).lineLimit(2)
            }
            Scroll(limit: 190) {
                Text(approval.detail).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).padding(10)
            }
            .background(Color.ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 8) {
                CardButton("Allow") { if isReady { answer(approval, .allow) } }
                CardButton("Deny", isMain: false) { if isReady { answer(approval, .deny) } }
                Spacer()
                if waiting > 0 { Text("\(waiting) more").font(.system(size: 11)).foregroundStyle(Color.ink.opacity(0.72)) }
                Button("Go to terminal") { answer(approval, .terminal) }.buttonStyle(PressStyle())
                    .font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.78))
            }
            .opacity(isReady ? 1 : 0.5)
        }
        .task {
            try? await Task.sleep(for: .seconds(0.6))
            if !Task.isCancelled { isReady = true }
        }
    }
}

// MARK: - Finished

struct FinishedCard: View {
    let session: Session
    let note: String?
    let actions: CardActions
    let select: (Session) -> Void
    @State private var reply = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(agent: session.agent, title: session.project, detail: session.turn.hitLimit ? "Stopped by its limit" : "Finished")
            if session.turn.files.count > 0 || session.turn.tests != nil { facts }
            if let message = session.turn.message {
                Scroll(limit: 170) {
                    Text(Self.plain(message)).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.9)).textSelection(.enabled)
                }
            }
            if session.mac == nil {
                LineField(text: $reply, hint: "Reply to \(session.agent.name)", onSubmit: send)
                    .padding(.horizontal, 12).frame(height: 32).background(Color.ink.opacity(0.12), in: Capsule())
            }
            HStack(spacing: 8) {
                if reply.isEmpty { CardButton("Open it") { select(session) } } else { CardButton("Send", action: send) }
                CardButton("Close", isMain: false, action: actions.close)
                if let note { Text(note).font(.system(size: 11.5)).foregroundStyle(Color.ink.opacity(0.78)).lineLimit(2) }
            }
        }
    }

    private func send() {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        reply = ""
        actions.reply(session, text)
    }

    private var facts: some View {
        HStack(spacing: 12) {
            let turn = session.turn
            if turn.files.count > 0 {
                Text(turn.files.count == 1 ? "1 file" : "\(turn.files.count) files")
                Text("+\(turn.added)").foregroundStyle(Color.good)
                Text("−\(turn.removed)").foregroundStyle(Color.bad)
            }
            switch turn.tests {
            case .passed: Label("Tests passed", systemImage: "checkmark.circle.fill").foregroundStyle(Color.good)
            case .failed: Label("Tests failed", systemImage: "xmark.circle.fill").foregroundStyle(Color.warn)
            case nil: EmptyView()
            }
        }
        .font(.system(size: 11.5, weight: .medium)).monospacedDigit().labelStyle(.titleAndIcon)
    }

    /// Bold, code and links as they were meant, with line breaks kept.
    static func plain(_ message: String) -> AttributedString {
        (try? AttributedString(markdown: message, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(message)
    }
}

// MARK: - Wrap

private struct WrapCard: View {
    let wrap: Wrap
    let note: String?
    let actions: CardActions
    private static let width = NotchModel.openWidth - 2 * NotchModel.margin

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SlidingPicker(values: Wrap.Span.allCases, selection: Binding { wrap.span } set: { var next = wrap; next.span = $0; actions.changeWrap(next) }, height: 24) {
                    Text($0.rawValue).font(.system(size: 12, weight: .medium))
                }
                Spacer()
                Toggle("Project name", isOn: Binding { wrap.showsProject } set: { var next = wrap; next.showsProject = $0; actions.changeWrap(next) })
                    .toggleStyle(.checkbox).font(.system(size: 11.5))
            }
            if wrap.isEmpty {
                Text("Nothing to show yet. Perch starts counting when an agent works.").font(.system(size: 12))
                    .foregroundStyle(Color.ink.opacity(0.78)).frame(maxWidth: .infinity, minHeight: 60)
            } else {
                let scale = Self.width / WrapPicture.size.width
                WrapPicture(wrap: wrap).scaleEffect(scale, anchor: .topLeading)
                    .frame(width: Self.width, height: WrapPicture.size.height * scale, alignment: .topLeading)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.ink.opacity(0.14)) }
            }
            HStack(spacing: 8) {
                if !wrap.isEmpty {
                    CardButton("Copy picture") { actions.copyWrap(wrap) }
                    CardButton("Save", isMain: false) { actions.saveWrap(wrap) }
                }
                CardButton("Close", isMain: false, action: actions.close)
                if let note { Text(note).font(.system(size: 11.5)).foregroundStyle(Color.ink.opacity(0.78)) }
            }
        }
    }
}
