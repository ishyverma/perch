import AppKit

/// Sends what is written in the notch, and holds what was written to a busy agent until
/// it is done.
@MainActor
final class Messenger {
    private let model: NotchModel
    private var noteEnd: DispatchWorkItem?
    /// Replaced in tests and demos, whose agents have no terminal.
    var canType: (Session) -> Bool = TerminalReply.canType
    var type: (String, Session, Bool) async -> TerminalReply.Outcome = { await TerminalReply.send($0, to: $1, fallsBack: $2) }
    var start: (Agent, String, String) -> Void = { _, _, _ in }

    init(model: NotchModel) { self.model = model }

    func sendDraft() {
        let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let aim = model.aim else { return }
        model.draft = ""
        switch aim {
        case .new(let agent, let folder): start(agent, folder, text)
        case .session: if let session = model.aimed { send(text, to: session) }
        case .ready:
            let all = model.ready
            Task {
                var sent = 0
                for session in all where await type(text, session, false) == .sent { sent += 1 }
                note(sent == all.count ? "Sent to \(sent)" : "Sent to \(sent) of \(all.count)")
            }
        }
    }

    /// At once, or when it is done with what it is doing now.
    func send(_ text: String, to session: Session) {
        guard let now = model.sessions.first(where: { $0.id == session.id }) else { return note("That one has closed") }
        if now.state == .working || now.state == .needsYou {
            model.queued[now.id, default: []].append(text)
            return note("\(now.project) gets it when it is done")
        }
        Task {
            switch await type(text, now, true) {
            case .sent: note("Sent to \(now.project)")
            case .copied, .failed: note("Copied. Paste it there with ⌘V")
            }
        }
    }

    func stop(_ session: Session) {
        Task { note(await TerminalReply.stop(session) ? "Told \(session.project) to stop" : "Only its own terminal can stop it") }
    }

    func unqueue(_ session: Session) { model.queued[session.id] = nil }

    /// Hands each agent that has just finished its next message.
    func update(_ sessions: [Session], previous: [String: SessionState]) {
        let reachable = Set(sessions.filter(canType).map(\.id))
        if model.reachable != reachable { model.reachable = reachable }
        let live = Set(sessions.map(\.id)), queued = model.queued.filter { live.contains($0.key) }
        if queued != model.queued { model.queued = queued }
        for session in sessions where session.state == .idle && !session.turn.hitLimit {
            guard let before = previous[session.id], before != .idle, let next = model.queued[session.id]?.first else { continue }
            Task {
                // Its prompt takes a moment to come back.
                try? await Task.sleep(for: .seconds(1))
                guard let now = model.sessions.first(where: { $0.id == session.id }), now.state == .idle, model.queued[session.id]?.first == next else { return }
                // Taken out first, so it can never be sent twice.
                model.queued[session.id]?.removeFirst()
                if model.queued[session.id]?.isEmpty == true { model.queued[session.id] = nil }
                if await type(next, now, false) != .sent {
                    model.queued[session.id, default: []].insert(next, at: 0)
                    note("Could not type to \(now.project)")
                }
            }
        }
    }

    private func note(_ text: String) {
        model.composerNote = text
        noteEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.model.composerNote = nil }
        noteEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: end)
    }
}
