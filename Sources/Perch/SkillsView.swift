import SwiftUI

/// A pill that slides under the chosen item, for the tabs and the filters.
struct SlidingPicker<Value: Hashable, Label: View>: View {
    let values: [Value]
    @Binding var selection: Value
    let height: CGFloat
    @ViewBuilder let label: (Value) -> Label
    /// Where each item sits. Measured by hand, because `matchedGeometryEffect` kept
    /// the panel re-rendering even while it was closed.
    @State private var places: [Value: CGRect] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { value in
                Button { selection = value } label: {
                    label(value).padding(.horizontal, 10).frame(height: height).contentShape(Capsule())
                        .foregroundStyle(Color.ink.opacity(value == selection ? 1 : 0.62))
                }
                .buttonStyle(PressStyle())
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("picker")) } action: { places[value] = $0 }
                .accessibilityAddTraits(value == selection ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            if let place = places[selection] {
                Capsule().fill(Color.ink.opacity(0.17)).frame(width: place.width, height: height).offset(x: place.minX)
            }
        }
        .coordinateSpace(name: "picker")
        .animation(reduceMotion ? Motion.reduced : Motion.highlightLead, value: selection)
    }
}

struct SkillsView: View {
    /// Nil while loading.
    let skills: [Skill]?
    @Binding var filter: Agent?
    let onSelect: (Skill) -> Void
    let isOpen: Bool
    @State private var viewport = CGRect.zero
    private static let rowHeight: CGFloat = 42

    private static let maxList = NotchModel.skillsHeight - NotchModel.skillFilterHeight
    private var listHeight: CGFloat { CGFloat(shown.count) * Self.rowHeight + 10 }
    private var overflows: Bool { listHeight > Self.maxList }

    private var shown: [Skill] { (skills ?? []).filter { filter == nil || $0.agent == filter } }
    private var agents: [Agent] { Agent.allCases.filter { agent in (skills ?? []).contains { $0.agent == agent } } }

    var body: some View {
        VStack(spacing: 0) {
            if let skills, !skills.isEmpty {
                SlidingPicker(values: [nil] + agents.map(Optional.some), selection: $filter, height: 24) { agent in
                    HStack(spacing: 5) {
                        if let agent { Logo(agent: agent, size: 13) }
                        Text(agent?.name ?? "All")
                        Text("\(skills.filter { agent == nil || $0.agent == agent }.count)").opacity(0.6).monospacedDigit()
                    }
                    .font(.system(size: 11.5, weight: .medium))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: NotchModel.skillFilterHeight)
                ScrollView {
                    let shown = shown
                    HighlightRows(count: shown.count, rowHeight: Self.rowHeight, isOpen: isOpen, viewport: viewport,
                                  tint: { shown.indices.contains($0) ? shown[$0].agent.tint : Color.ink }) {
                        LazyVStack(spacing: 0) {
                            ForEach(shown) { skill in
                                Button { onSelect(skill) } label: { row(skill, isActive: false).contentShape(Rectangle()) }
                                    .buttonStyle(PressStyle())
                                    .accessibilityLabel("\(skill.name), \(skill.agent.name), \(skill.source)")
                            }
                        }
                    } bright: { index in
                        if shown.indices.contains(index) { row(shown[index], isActive: true) }
                    }
                    .padding(.bottom, 10)
                }
                .scrollIndicators(.never)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("page")) } action: { viewport = $0 }
                // Rows fade out at the bottom edge instead of being cut.
                .mask { LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: overflows ? .clear : .black, location: 1)], startPoint: .top, endPoint: .bottom) }
                .frame(height: min(listHeight, Self.maxList))
                .id(filter)
                .transition(.opacity)
            } else {
                Text(skills == nil ? "Looking for skills" : "No skills installed for Claude Code or Codex")
                    .font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, NotchModel.margin).padding(.top, 6).padding(.bottom, 18)
            }
        }
        .animation(Motion.swap, value: filter)
    }

    private func row(_ skill: Skill, isActive: Bool) -> some View {
        HStack(spacing: 10) {
            Logo(agent: skill.agent, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(skill.name).font(.system(size: 13, weight: .semibold))
                Text(skill.detail).font(.system(size: 11.5)).foregroundStyle(Color.ink.opacity(isActive ? 0.95 : 0.7))
            }
            Spacer(minLength: 8)
            Text(skill.source).font(.system(size: 11)).foregroundStyle(Color.ink.opacity(isActive ? 0.95 : 0.7)).layoutPriority(1)
        }
        .lineLimit(1)
        .padding(.horizontal, NotchModel.margin)
        .frame(height: Self.rowHeight)
    }
}
