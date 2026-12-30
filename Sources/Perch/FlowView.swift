import SwiftUI

/// Sign-in and what comes right after it, inside the notch instead of in pop-ups.
enum Flow: Equatable {
    case browser
    case failed(String)
    /// Signed in, and deciding about sharing.
    case welcome(email: String, team: String?)
}

struct FlowView: View {
    let flow: Flow
    let actions: NotchActions
    /// The panel is exactly as tall as the card needs.
    let onHeight: (CGFloat) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            icon.font(.system(size: 24, weight: .medium)).frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.78)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    switch flow {
                    case .browser:
                        button("Open browser again", actions.signIn)
                        button("Cancel", isMain: false, actions.endFlow)
                    case .failed:
                        button("Try again", actions.signIn)
                        button("Close", isMain: false, actions.endFlow)
                    case .welcome:
                        button("Share this Mac", actions.shareFromWelcome)
                        button("Not now", isMain: false, actions.endFlow)
                    }
                }
                .padding(.top, 9)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, NotchModel.margin).padding(.top, 14).padding(.bottom, 18)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
    }

    @ViewBuilder private var icon: some View {
        switch flow {
        case .browser: Image(systemName: "safari").symbolEffect(.pulse)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warn)
        case .welcome: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.good)
        }
    }

    private var title: String {
        switch flow {
        case .browser: "Finish in your browser"
        case .failed: "Sign-in did not finish"
        case .welcome(_, let team): team.map { "You are in \($0)" } ?? "You are signed in"
        }
    }

    private var detail: String {
        switch flow {
        case .browser: "Sign in there, and the notch opens again by itself."
        case .failed(let reason): reason
        case .welcome(let email, let team):
            if team != nil {
                "Share this Mac so your team sees your agents: which one, on what project, and for how long. Never your prompts or code."
            } else {
                "\(email). Share this Mac to see its agents on your other Macs. Your prompts and code are never sent."
            }
        }
    }

    private func button(_ title: String, isMain: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(isMain ? Color.paper : Color.ink)
                .padding(.horizontal, 14).frame(height: 28).background(Color.ink.opacity(isMain ? 1 : 0.16), in: Capsule())
        }
        .buttonStyle(PressStyle())
    }
}
