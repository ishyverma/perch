import SwiftUI

/// What the person's other Macs, and their team, are running.
struct MacsView: View {
    @ObservedObject var model: NotchModel
    let actions: NotchActions
    @State private var viewport = CGRect.zero
    private static let rowHeight: CGFloat = 42
    private static let controlsHeight: CGFloat = 42

    private struct Item: Identifiable {
        /// Nil for a teammate with nothing to show yet.
        let mac: RemoteMac?
        var waiting: WaitingMember?
        let session: Session?
        let endedAt: Date?
        /// Runs here, so it can be kept private.
        var isMine = false
        var id: String { "\(mac?.id ?? waiting?.id ?? "")|\(session?.id ?? "")" }
    }

    /// Live sessions first, then what finished in the last hour. A quiet Mac still gets a row.
    private var items: [Item] {
        mine + model.macs.filter { !$0.isThis }.flatMap { mac -> [Item] in
            let recent = mac.records.filter { $0.endedAt.map { Date().timeIntervalSince($0) < 3600 } ?? true }
                .sorted { ($0.endedAt == nil ? 0 : 1, $0.session.state.sortOrder) < ($1.endedAt == nil ? 0 : 1, $1.session.state.sortOrder) }
            return recent.isEmpty ? [Item(mac: mac, session: nil, endedAt: nil)] : recent.prefix(6).map { Item(mac: mac, session: $0.session, endedAt: $0.endedAt) }
        } + model.waiting.map { Item(mac: nil, waiting: $0, session: nil, endedAt: nil) }
    }

    /// Straight from this Mac, because private ones are not on the site.
    private var mine: [Item] {
        guard model.isSharing else { return [] }
        return model.sessions.filter { $0.state != .open }.map { Item(mac: nil, session: $0, endedAt: nil, isMine: true) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if case .signedOut = model.account {
                message("See the agents on all your Macs", "Sign in on each one. Teams can share too.", "Sign in", actions.signIn)
            } else {
                // On top, so a switch stays under the pointer when its rows come and go.
                controls
                list
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var list: some View {
        let items = items
        return Group {
            if items.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.isSharing ? "Waiting for the first update" : "Nothing is shared yet").font(.system(size: 13, weight: .semibold))
                    Text(model.isSharing ? "Turn on sharing on your other Macs too." : "Turn on sharing above, on each Mac you want to see here.")
                        .font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.72))
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, NotchModel.margin).padding(.top, 4).padding(.bottom, 18)
            } else {
                ScrollView {
                    HighlightRows(count: items.count, rowHeight: Self.rowHeight, isOpen: model.isOpen && model.tab == .macs, viewport: viewport,
                                  tint: { items.indices.contains($0) ? items[$0].session?.agent.tint ?? Color.ink : Color.ink }) {
                        VStack(spacing: 0) { 
                            ForEach(items) { item in
                                if item.isMine, let session = item.session {
                                    Button { actions.togglePrivate(session) } label: { row(item, isActive: false).contentShape(Rectangle()) }
                                        .buttonStyle(RowStyle())
                                        .accessibilityHint("Shows or hides this agent on other Macs")
                                        .help("Click to share this agent, or keep it off other Macs")
                                } else {
                                    row(item, isActive: false)
                                }
                            }
                        }
                    } bright: { index in
                        if items.indices.contains(index) { row(items[index], isActive: true) }
                    }
                }
                .scrollIndicators(.never)
                .contentMargins(.bottom, 8)
                .frame(height: min(CGFloat(items.count) * Self.rowHeight + 8, NotchModel.skillsHeight - Self.controlsHeight))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("page")) } action: { viewport = $0 }
            }
        }
    }

    private func row(_ item: Item, isActive: Bool) -> some View {
        let quiet = Color.ink.opacity(isActive ? 0.95 : 0.72)
        let isOnline = item.mac?.isOnline() ?? false
        let isPrivate = item.isMine && item.session.map { model.privateAgents.contains(Sync.privacyKey($0)) } ?? false
        return HStack(spacing: 10) {
            if let session = item.session {
                Logo(agent: session.agent, size: 20).opacity(isPrivate ? 0.45 : 1)
            } else {
                Image(systemName: item.waiting == nil ? "laptopcomputer" : "person.crop.circle.badge.questionmark").font(.system(size: 14)).frame(width: 20).foregroundStyle(quiet)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text((item.isMine ? nil : item.session?.title) ?? item.session?.project ?? item.waiting?.name ?? item.mac?.name ?? "").font(.system(size: 13, weight: .semibold))
                Text(item.waiting?.reason ?? (item.isMine ? "This Mac, \(item.session?.agent.name ?? "")" : item.session == nil ? (isOnline ? "No agents running" : "Away") : item.mac?.name ?? "")).font(.system(size: 11.5)).foregroundStyle(quiet)
            }
            Spacer(minLength: 8)
            if item.isMine {
                HStack(spacing: 6) {
                    // The same words in the bright copy, or the two would show at once.
                    Text(isPrivate ? "Private" : "Shared")
                    Image(systemName: isPrivate ? "eye.slash.fill" : "eye.fill").frame(width: 18)
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(isPrivate ? Color.warn : quiet).layoutPriority(1)
            } else if let session = item.session {
                let state = item.endedAt != nil ? "Closed" : isOnline ? label(session.state) : "Away"
                VStack(alignment: .trailing, spacing: 1) {
                    Text(state).foregroundStyle(state == "Needs a reply" ? Color.warn : state == "Ready" ? Color.good : Color.ink)
                    Text(session.title == nil ? session.agent.name : session.project).foregroundStyle(quiet)
                }
                .font(.system(size: 11)).layoutPriority(1)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, NotchModel.margin)
        .frame(height: Self.rowHeight)
    }

    private func label(_ state: SessionState) -> String {
        switch state {
        case .working: "Working"
        case .needsYou: "Needs a reply"
        case .idle: "Ready"
        case .running: "Running"
        case .open: "Open"
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            toggle("Share this Mac", isOn: model.isSharing, action: actions.toggleSharing)
            if model.isSharing { toggle("Task titles", isOn: model.sharesTitles, action: actions.toggleTitles) }
            Spacer()
            if model.syncStatus == .offline { Text("Offline").font(.system(size: 11)).foregroundStyle(Color.warn) }
            Button(model.team ?? "Teams", action: actions.openTeam).buttonStyle(PressStyle())
                .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.ink.opacity(0.85)).lineLimit(1)
        }
        .padding(.horizontal, NotchModel.margin)
        .frame(height: Self.controlsHeight - 8).padding(.bottom, 8)
    }

    private func toggle(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Capsule().fill(isOn ? Color.good : Color.ink.opacity(0.25)).frame(width: 26, height: 16)
                    .overlay(alignment: isOn ? .trailing : .leading) { Circle().fill(.white).padding(2) }
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .animation(Motion.highlightLead, value: isOn)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func message(_ title: String, _ detail: String, _ button: String, _ action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.72))
            Button(action: action) {
                Text(button).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.paper).padding(.horizontal, 14).frame(height: 26).background(Color.ink, in: Capsule())
            }
            .buttonStyle(PressStyle()).padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, NotchModel.margin).padding(.top, 8).padding(.bottom, 18)
    }
}
