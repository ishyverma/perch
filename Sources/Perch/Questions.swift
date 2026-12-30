import SwiftUI

/// One thing Claude asks, with the answers it offers.
struct Question: Equatable {
    struct Option: Equatable { let label: String; let detail: String? }
    let text: String
    let header: String?
    let options: [Option]
    let takesSeveral: Bool

    /// Nil when any of it is not understood, which leaves it all to the terminal.
    static func read(_ input: [String: Any]) -> [Question]? {
        guard let list = input["questions"] as? [[String: Any]], !list.isEmpty else { return nil }
        let questions = list.compactMap { raw -> Question? in
            guard let text = raw["question"] as? String, let options = raw["options"] as? [[String: Any]], !options.isEmpty else { return nil }
            let read = options.compactMap { option in (option["label"] as? String).map { Option(label: $0, detail: option["description"] as? String) } }
            return read.count == options.count ? Question(text: text, header: raw["header"] as? String, options: read, takesSeveral: raw["multiSelect"] as? Bool ?? false) : nil
        }
        return questions.count == list.count ? questions : nil
    }
}

extension Approval {
    /// Claude gets its own question back, with the answers filled in.
    func choosing(_ picks: [String: String]) -> Answer {
        guard var input = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] else { return .terminal }
        input["answers"] = picks
        return .decision(Self.reply(["behavior": "allow", "updatedInput": input]))
    }

    /// Yes. Claude ignores a bare yes to a plan, and takes one that hands the plan back.
    var agreeing: Answer {
        guard plan != nil, let input = try? JSONSerialization.jsonObject(with: input) else { return .allow }
        return .decision(Self.reply(["behavior": "allow", "updatedInput": input]))
    }

    /// Says no, and what to do instead.
    static func revising(_ wish: String) -> Answer {
        .decision(reply(["behavior": "deny", "message": "The user wants changes, and wrote this in Perch: \(wish)"]))
    }

    private static func reply(_ decision: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]], options: .withoutEscapingSlashes)
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// Asks one question at a time.
struct QuestionCard: View {
    let approval: Approval
    let answer: (Approval, Approval.Answer) -> Void
    @State private var at = 0
    @State private var answers: [String: String] = [:]
    @State private var picked: Set<String> = []
    @State private var other = ""
    /// The card can arrive right under a click meant for something else.
    @State private var isReady = false

    private var question: Question { approval.questions[min(at, approval.questions.count - 1)] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(agent: .claude, title: "Claude asks", detail: approval.questions.count > 1 ? "\(approval.project), \(at + 1) of \(approval.questions.count)" : approval.project)
            Text(question.text).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            Scroll(limit: 230) {
                VStack(spacing: 5) {
                    ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in row(index, option) }
                }
            }
            LineField(text: $other, hint: "Something else", onSubmit: next)
                .padding(.horizontal, 12).frame(height: 32).background(Color.ink.opacity(0.1), in: Capsule())
            HStack(spacing: 8) {
                if canGoOn { CardButton(at + 1 < approval.questions.count ? "Next" : "Answer", action: next) }
                if at > 0 { CardButton("Back", isMain: false) { at -= 1; (picked, other) = ([], "") } }
                Spacer()
                Button("Go to terminal") { answer(approval, .terminal) }.buttonStyle(PressStyle())
                    .font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.78))
            }
        }
        .opacity(isReady ? 1 : 0.6)
        .task {
            try? await Task.sleep(for: .seconds(0.6))
            if !Task.isCancelled { isReady = true }
        }
    }

    private var typed: String { other.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canGoOn: Bool { !typed.isEmpty || !picked.isEmpty }

    private func row(_ index: Int, _ option: Question.Option) -> some View {
        Button {
            guard isReady else { return }
            if question.takesSeveral { picked.formSymmetricDifference([option.label]) } else { picked = [option.label]; next() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if question.takesSeveral {
                    Image(systemName: picked.contains(option.label) ? "checkmark.circle.fill" : "circle").font(.system(size: 12))
                } else {
                    Text("\(index + 1)").font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(Color.ink.opacity(0.65)).frame(width: 12)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label).font(.system(size: 12.5, weight: .semibold))
                    if let detail = option.detail, !detail.isEmpty { Text(detail).font(.system(size: 11.5)).foregroundStyle(Color.ink.opacity(0.75)) }
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color.ink.opacity(picked.contains(option.label) ? 0.22 : 0.09), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .keyboardShortcut(KeyEquivalent(Character("\(min(index + 1, 9))")), modifiers: .command)
    }

    private func next() {
        guard isReady, canGoOn else { return }
        // In the order they were offered, then whatever was typed.
        let chosen = question.options.map(\.label).filter(picked.contains) + (typed.isEmpty ? [] : [typed])
        answers[question.text] = chosen.joined(separator: ", ")
        (picked, other) = ([], "")
        if at + 1 < approval.questions.count { at += 1 } else { answer(approval, approval.choosing(answers)) }
    }
}

/// A whole plan, to approve or send back with a wish.
struct PlanCard: View {
    let approval: Approval
    let plan: String
    let answer: (Approval, Approval.Answer) -> Void
    @State private var wish = ""
    @State private var isReady = false

    private var typed: String { wish.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(agent: .claude, title: "Go ahead with this plan?", detail: approval.project)
            Scroll(limit: 320) { PlanText(plan: plan).padding(10) }
                .background(Color.ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            LineField(text: $wish, hint: "Or say what to change") { if isReady, !typed.isEmpty { answer(approval, Approval.revising(typed)) } }
                .padding(.horizontal, 12).frame(height: 32).background(Color.ink.opacity(0.1), in: Capsule())
            HStack(spacing: 8) {
                if typed.isEmpty {
                    CardButton("Go ahead") { if isReady { answer(approval, approval.agreeing) } }
                    CardButton("Keep planning", isMain: false) { if isReady { answer(approval, .deny) } }
                } else {
                    CardButton("Ask for changes") { if isReady { answer(approval, Approval.revising(typed)) } }
                }
                Spacer()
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

/// Headings, lists and code the way they were meant. Anything else is shown as written.
struct PlanText: View {
    enum Line: Equatable { case heading(String), item(String, depth: Int), code(String), text(String), gap }
    let plan: String

    static func lines(_ plan: String) -> [Line] {
        var isCode = false, lines: [Line] = []
        for raw in plan.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { isCode.toggle(); continue }
            if isCode { lines.append(.code(raw)); continue }
            let hashes = trimmed.prefix { $0 == "#" }.count
            if trimmed.isEmpty { if lines.last != .gap, !lines.isEmpty { lines.append(.gap) } }
            else if (1...6).contains(hashes), trimmed.dropFirst(hashes).hasPrefix(" ") { lines.append(.heading(String(trimmed.dropFirst(hashes + 1)))) }
            else if ["- ", "* ", "+ "].contains(where: trimmed.hasPrefix) { lines.append(.item(String(trimmed.dropFirst(2)), depth: raw.prefix { $0 == " " }.count / 2)) }
            else { lines.append(.text(trimmed)) }
        }
        return lines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(Self.lines(plan).enumerated()), id: \.offset) { _, line in
                switch line {
                case .heading(let text): Text(FinishedCard.plain(text)).font(.system(size: 13, weight: .bold)).padding(.top, 2)
                case .item(let text, let depth):
                    HStack(alignment: .firstTextBaseline, spacing: 6) { Text("•"); Text(FinishedCard.plain(text)) }.padding(.leading, CGFloat(depth) * 10)
                case .code(let text): Text(text.isEmpty ? " " : text).font(.system(size: 11, design: .monospaced))
                case .text(let text): Text(FinishedCard.plain(text))
                case .gap: Color.clear.frame(height: 3)
                }
            }
        }
        .font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.92)).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}
