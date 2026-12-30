import Foundation

/// Asks an agent for its limits, off the main thread and not too often. Waiting for it to
/// mention them would leave the panel empty until its next reply.
@MainActor
final class LimitAsker {
    enum Answer: Equatable {
        case limits([Limit])
        /// Signed in, on a plan without limits.
        case unlimited
        /// Not signed in, offline, or too old to ask.
        case failed
        /// Its command is not on this Mac.
        case absent
    }

    /// Without an answer, such as just after the Mac wakes, it is asked again this soon.
    static let retryDelay: TimeInterval = 15
    private static let retries = 2

    private let ask: @Sendable () -> Answer
    private let onAnswer: (Answer) -> Void
    private var askedAt = Date.distantPast
    private var failures = 0
    private(set) var isAsking = false

    init(ask: @escaping @Sendable () -> Answer, onAnswer: @escaping (Answer) -> Void) { (self.ask, self.onAnswer) = (ask, onAnswer) }

    /// Asks again only once the last answer is older than `age`.
    func refresh(olderThan age: TimeInterval = 0) {
        let age = failures > 0 ? min(age, Self.retryDelay) : age
        guard !isAsking, Date().timeIntervalSince(askedAt) >= age else { return }
        (isAsking, askedAt) = (true, Date())
        let ask = ask
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = ask()
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.finish(answer) } }
        }
    }

    private func finish(_ answer: Answer) {
        isAsking = false
        failures = answer == .failed ? failures + 1 : 0
        onAnswer(answer)
        guard failures > 0, failures <= Self.retries else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in
            MainActor.assumeIsolated { if let self, self.failures > 0 { self.refresh(olderThan: Self.retryDelay) } }
        }
    }
}
