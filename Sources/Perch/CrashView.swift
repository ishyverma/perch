import SwiftUI

/// Two logos back up, run into each other, and settle touching.
struct BumpingLogos: View {
    let collision: Collision
    let size: CGFloat
    /// Each change plays the crash again.
    let plays: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Pose { var gap = 0.5; var squash = 1.0; var spark = 0.0 }

    var body: some View {
        if reduceMotion {
            logos(Pose())
        } else {
            logos(Pose()).hidden().overlay {
                KeyframeAnimator(initialValue: Pose(), trigger: plays) { pose in logos(pose) } keyframes: { _ in
                    KeyframeTrack(\.gap) {
                        CubicKeyframe(0.95, duration: 0.16)
                        CubicKeyframe(0.40, duration: 0.10)
                        SpringKeyframe(0.80, duration: 0.18, spring: .snappy)
                        CubicKeyframe(0.42, duration: 0.10)
                        SpringKeyframe(0.50, duration: 0.30, spring: .bouncy)
                    }
                    KeyframeTrack(\.squash) {
                        LinearKeyframe(1, duration: 0.23)
                        CubicKeyframe(0.76, duration: 0.05)
                        SpringKeyframe(1, duration: 0.40, spring: .bouncy)
                    }
                    KeyframeTrack(\.spark) {
                        LinearKeyframe(0, duration: 0.24)
                        CubicKeyframe(1, duration: 0.06)
                        CubicKeyframe(0, duration: 0.28)
                    }
                }
            }
        }
    }

    private func logos(_ pose: Pose) -> some View {
        ZStack {
            Logo(agent: collision.first.agent, size: size).scaleEffect(x: pose.squash, anchor: .trailing)
                .rotationEffect(.degrees((1 - pose.squash) * -40)).offset(x: -size * pose.gap)
            Logo(agent: collision.second.agent, size: size).scaleEffect(x: pose.squash, anchor: .leading)
                .rotationEffect(.degrees((1 - pose.squash) * 40)).offset(x: size * pose.gap)
            Image(systemName: "burst.fill").font(.system(size: size * 0.8)).foregroundStyle(.yellow)
                .scaleEffect(0.5 + pose.spark * 0.9).opacity(pose.spark).offset(y: -size * 0.45)
        }
        .frame(width: size * 2.1, height: size)
        .accessibilityHidden(true)
    }
}

struct CrashBanner: View {
    let collision: Collision
    let plays: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            BumpingLogos(collision: collision, size: 20, plays: plays)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(collision.who) are both editing").foregroundStyle(Color.ink.opacity(0.85)).font(.system(size: 11))
                Text(collision.file).font(.system(size: 13, weight: .semibold)).truncationMode(.middle)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Button("Dismiss", action: onDismiss).buttonStyle(PressStyle())
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.ink.opacity(0.75))
        }
        .padding(.horizontal, 10)
        .frame(height: NotchModel.bannerHeight - 6)
        .background(Color.bad.opacity(0.26), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 8)
        .frame(height: NotchModel.bannerHeight, alignment: .top)
        .help(collision.path)
    }
}
