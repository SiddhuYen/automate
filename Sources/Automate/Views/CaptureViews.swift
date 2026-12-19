import AppKit
import SwiftUI
import AutomateCore

/// "Message Automate": a one-line box. On the Inbox page what you type goes to the Automate Inbox thread; on the
/// Calendar page (`calendar`) each message starts its own Calendar thread.
struct CaptureBox: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @FocusState private var focused: Bool
    var calendar = false
    var placeholder = "Message Automate… e.g. \"sat english class tmrw at 3\""

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: calendar ? "calendar.badge.plus" : "tray.and.arrow.down").foregroundStyle(Color.accentColor)
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...3)
                .focused($focused)
                .onSubmit(send)
            Button("Send", action: send)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(calendar ? "Starts a new Calendar thread for this message: it plans, edits tracks, writes calendar blocks and launches work. Threads share one memory."
                      : "The Automate Inbox puts it on your calendar, in your tracks, sets reminders, or hands it to a thread")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(focused ? 0.5 : 0.18)))
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if calendar { model.startCalendarThread(t) } else { model.capture(t) }
        text = ""
    }
}

/// Recent captures and what the Inbox did with each.
struct CapturedList: View {
    @Environment(AppModel.self) private var model
    var limit = 8

    var body: some View {
        let recent = Array(model.captures.reversed().prefix(limit))
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Captured", systemImage: "tray.and.arrow.down").font(.headline)
                    Spacer()
                    if let id = model.captureThreadId {
                        Button("Open Automate Inbox") { model.selection = .thread(id) }.buttonStyle(.link)
                    }
                }
                ForEach(recent) { CaptureRow(capture: $0) }
            }
        }
    }
}

struct CaptureRow: View {
    @Environment(AppModel.self) private var model
    let capture: Capture

    var body: some View {
        let c = capture
        HStack(alignment: .top, spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(c.text).lineLimit(2).textSelection(.enabled)
                    Spacer(minLength: 4)
                    Text((c.source == "email" ? "✉️ " : c.cameByText ? "📱 " : "") + c.receivedAt.formatted(.relative(presentation: .named)))
                        .font(.caption).foregroundStyle(.secondary).fixedSize()
                }
                switch c.status {
                case .waiting:
                    Text("Waiting for the Inbox to finish the one before").font(.caption).foregroundStyle(.secondary)
                case .processing:
                    Text("Working on it…").font(.caption).foregroundStyle(.secondary)
                case .failed:
                    Text(c.error ?? "Failed").font(.caption).foregroundStyle(.red).lineLimit(3)
                case .toFile:
                    HStack(spacing: 8) {
                        Text("From email, not matched to a goal").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if let s = c.suggest {
                            Button("Note on \(model.nodeLabel(s, short: true) ?? s)") { model.fileAsNote(c) }.controlSize(.small)
                        }
                        Button("Send to Inbox") { model.sendFilingToInbox(c) }.controlSize(.small)
                            .help("Let the Automate Inbox thread file it (tasks, calendar, notes)")
                        Button("Dismiss") { model.removeCapture(c.id) }.controlSize(.small)
                    }
                case .done:
                    ForEach(Array(c.outcome.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption)
                            .foregroundStyle(line.hasPrefix("✗") ? Color.red : Color.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .contextMenu {
            Button("Send Again") { model.capture(c.text) }
            if let id = model.captureThreadId { Button("Open Automate Inbox") { model.selection = .thread(id) } }
            Button("Remove from List", role: .destructive) { model.removeCapture(c.id) }
        }
    }

    @ViewBuilder private var icon: some View {
        switch capture.status {
        case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
        case .processing: ProgressView().controlSize(.small)
        case .done: Image(systemName: capture.outcome.contains { $0.hasPrefix("✗") } ? "exclamationmark.circle" : "checkmark.circle.fill")
            .foregroundStyle(capture.outcome.contains { $0.hasPrefix("✗") } ? Color.orange : Color.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .toFile: Image(systemName: "envelope.badge").foregroundStyle(.blue)
        }
    }
}

// MARK: - Threads by track

/// Every thread grouped by the track it's filed under (unfiled ones in their own group, stale ones flagged), by project,
/// or Recent: all of them by last activity, newest first. The search field filters every mode.
struct ThreadsByTrackView: View {
    @Environment(AppModel.self) private var model
    @State private var showAllUnfiled = false
    @State private var recentLimit = 150
    @State private var search = ""
    /// "track" | "project" | "recent". Starts from the old By Project switch so nobody's choice is lost.
    @AppStorage("threadsPageMode") private var mode = UserDefaults.standard.bool(forKey: "threadsByProject") ? "project" : "track"

    var body: some View {
        Group {
            switch mode {
            case "project": byProjectList
            case "recent": recentList
            default: byTrackList
            }
        }
        .navigationTitle("Threads")
        .searchable(text: $search, placement: .toolbar, prompt: "Filter threads")
        .toolbar {
            Picker("Group", selection: $mode) {
                Text("By Track").tag("track")
                Text("By Project").tag("project")
                Text("Recent").tag("recent")
            }
            .pickerStyle(.segmented)
            .help("Group threads by the track they're filed under or by project folder, or list them all by last activity")
        }
    }

    /// Threads that aren't archived and match the search (title, project, node).
    private var liveThreads: [ChatThread] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return model.threads.filter { t in
            !t.archived && (q.isEmpty || ThreadSearch.matches(q, [t.title, model.project(for: t)?.name ?? "Research",
                                                                  model.nodeLabel(t.trackNode) ?? ""]))
        }
    }

    private var recentList: some View {
        let all = liveThreads.sorted { $0.updatedAt > $1.updatedAt }
        return List {
            ForEach(all.prefix(recentLimit)) { RecentThreadRow(thread: $0) }
            if all.count > recentLimit {
                Button("Show all \(all.count)") { recentLimit = .max }.buttonStyle(.link)
            }
        }
        .navigationSubtitle("\(all.count) threads · newest first")
    }

    private var byProjectList: some View {
        let live = liveThreads.sorted { $0.updatedAt > $1.updatedAt }
        let groups = Dictionary(grouping: live) { $0.projectId }
        return List {
            ForEach(model.projects.filter { groups[$0.id] != nil }) { p in
                Section(p.name) { ForEach(groups[p.id]!.prefix(30)) { row($0, stale: false) } }
            }
            if let research = groups[nil] { Section("Research") { ForEach(research.prefix(40)) { row($0, stale: false) } } }
        }
        .navigationSubtitle("\(live.count) threads")
    }

    private var byTrackList: some View {
        let live = liveThreads
        let stale = Set(model.staleThreads.map(\.id))
        let filed = Dictionary(grouping: live.filter { $0.trackNode != nil }) { NodeAddress($0.trackNode!)?.track ?? "" }
        let unfiled = live.filter { $0.trackNode == nil }.sorted { $0.updatedAt > $1.updatedAt }
        return List {
            if !stale.isEmpty {
                Section {
                    ForEach(live.filter { stale.contains($0.id) }) { row($0, stale: true) }
                } header: {
                    Label("Idle 3+ days on an open task", systemImage: "zzz")
                }
            }
            ForEach(model.tracks) { track in
                if let ts = filed[track.id], !ts.isEmpty {
                    Section(track.name) {
                        ForEach(ts.sorted { ($0.trackNode ?? "", $0.updatedAt) < ($1.trackNode ?? "", $1.updatedAt) }) {
                            row($0, stale: stale.contains($0.id))
                        }
                    }
                }
            }
            let orphans = filed.filter { key, _ in !model.tracks.contains { $0.id == key } }.flatMap(\.value)
            if !orphans.isEmpty {
                Section("Filed under a track that's gone") { ForEach(orphans) { row($0, stale: false) } }
            }
            Section {
                ForEach(showAllUnfiled ? unfiled : Array(unfiled.prefix(25))) { row($0, stale: false) }
                if unfiled.count > 25 {
                    Button(showAllUnfiled ? "Show fewer" : "Show all \(unfiled.count)") { showAllUnfiled.toggle() }
                        .buttonStyle(.link)
                }
            } header: {
                Text("Inbox: not filed under a track (\(unfiled.count))")
            } footer: {
                Text("Right-click a thread → File Under Track to give it a node: it then gets that node's context and leaves handoffs there.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationSubtitle("\(live.count - unfiled.count) filed · \(unfiled.count) not filed")
    }

    private func row(_ t: ChatThread, stale: Bool) -> some View {
        Button { model.selection = .thread(t.id) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if model.isTrackChat(t) {
                            Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(.tint)
                                .help("This node's track chat (Chat on the Tracks page)")
                        }
                        Text(t.title).lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        if let label = model.nodeLabel(t.trackNode, short: true) {
                            Text(label).lineLimit(1)
                        } else {
                            Text(model.project(for: t)?.name ?? "Research")
                        }
                        Text("·")
                        Text(t.updatedAt.formatted(.relative(presentation: .named)))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.runningThreadIds.contains(t.id) { ProgressView().controlSize(.small) }
                if stale {
                    Label("idle", systemImage: "zzz").font(.caption).foregroundStyle(.orange)
                        .help("No activity for 3+ days and its task is still open")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { FileUnderMenu(thread: t) }
    }
}

/// One row of the Recent list: kind icon, title, project, node chip, status, relative time. Click opens the thread.
struct RecentThreadRow: View {
    @Environment(AppModel.self) private var model
    let thread: ChatThread

    var body: some View {
        let t = thread
        let st = model.threadStatus(t)
        Button { model.selection = .thread(t.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: kindIcon).foregroundStyle(.secondary).frame(width: 18).help(kindHelp)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(t.title).lineLimit(1)
                        if t.isOnPhone { Image(systemName: "iphone").font(.caption).foregroundStyle(.secondary) }
                    }
                    HStack(spacing: 6) {
                        Text(model.project(for: t)?.name ?? "Research").font(.caption).foregroundStyle(.secondary)
                        if let node = t.trackNode { NodeChip(address: node) }
                    }
                }
                Spacer()
                Label(st.label, systemImage: st.icon).font(.caption)
                    .foregroundStyle(st.label == "failed" ? Color.orange : st.label == "done" ? Color.secondary : Color.accentColor)
                Text(t.updatedAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.tertiary)
                    .frame(width: 96, alignment: .trailing)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { FileUnderMenu(thread: t) }
    }

    private var kindIcon: String {
        if thread.id == model.captureThreadId { return "tray" }
        if thread.calendarChat == true { return "calendar" }
        if model.isTrackChat(thread) { return "bubble.left.and.bubble.right" }
        if thread.reportsTo != nil { return "arrow.turn.down.right" }
        if thread.isCoordinator == true { return "arrow.triangle.branch" }
        return "bubble.left"
    }

    private var kindHelp: String {
        if thread.id == model.captureThreadId { return "Automate Inbox" }
        if thread.calendarChat == true { return "Calendar thread" }
        if model.isTrackChat(thread) { return "Track chat" }
        if let parent = thread.reportsTo { return "Dispatched by \(model.threads.first { $0.id == parent }?.title ?? "a coordinator")" }
        if thread.isCoordinator == true { return "Coordinator" }
        return "Thread"
    }
}

/// "File Under Track": every track, then its goals and tasks (indented), plus "Not Filed".
struct FileUnderMenu: View {
    @Environment(AppModel.self) private var model
    let thread: ChatThread

    var body: some View {
        Menu("File Under Track") {
            ForEach(model.tracks) { track in
                Menu(track.name) {
                    Button(track.name + " (whole track)") { model.fileThread(thread.id, under: NodeAddress(track: track.id)) }
                    Divider()
                    ForEach(Self.flatten(track.root, path: []), id: \.0) { path, node, depth in
                        Button(String(repeating: "   ", count: depth) + (node.isTask ? "• " : "") + node.title) {
                            model.fileThread(thread.id, under: NodeAddress(track: track.id, path: path))
                        }
                    }
                }
            }
            if thread.trackNode != nil {
                Divider()
                Button("Not Filed") { model.fileThread(thread.id, under: nil) }
            }
        }
    }

    /// Open nodes (and the one it's filed under), depth-first, at most 3 levels down.
    static func flatten(_ n: TrackNode, path: [String], depth: Int = 0) -> [([String], TrackNode, Int)] {
        guard depth < 4 else { return [] }
        return n.children.filter { !Tracks.isComplete($0) || !$0.isTask }.flatMap { c -> [([String], TrackNode, Int)] in
            [(path + [c.id], c, depth)] + flatten(c, path: path + [c.id], depth: depth + 1)
        }
    }
}

/// The node a thread is filed under, as a chip (click → that node on the Tracks page).
struct NodeChip: View {
    @Environment(AppModel.self) private var model
    let address: String

    var body: some View {
        if let a = NodeAddress(address) {
            Button {
                model.openTrackId = a.track
                model.openTrackPath = Array(a.path.dropLast(model.tracks.node(at: a)?.isTask == true ? 1 : 0))
                model.selection = .tracks
            } label: {
                Label(model.nodeLabel(address, short: true) ?? address, systemImage: "flag")
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.indigo.opacity(0.12), in: Capsule())
                    .foregroundStyle(Color.indigo)
            }
            .buttonStyle(.plain)
            .help("Filed under \(model.nodeLabel(address) ?? address). It gets this node's context and leaves handoffs in its notes.")
        }
    }
}

/// A node's notes (newest first) and the threads filed under it, shown when you focus on a node.
struct NodeNotesPanel: View {
    @Environment(AppModel.self) private var model
    let address: NodeAddress

    var body: some View {
        let entries = NodeNotes.entries(at: address, in: model.store.tracksNotesDir).reversed().prefix(5)
        let linked = model.threads.filter { t in
            !t.archived && t.trackNode.flatMap(NodeAddress.init).map { address.contains($0) } == true
        }
        VStack(alignment: .leading, spacing: 8) {
            if !linked.isEmpty {
                Text("Threads here").font(.headline)
                ForEach(linked) { t in
                    Button { model.selection = .thread(t.id) } label: {
                        HStack {
                            Image(systemName: "bubble.left")
                            Text(t.title).lineLimit(1)
                            Spacer()
                            Text(t.updatedAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                Text("Notes").font(.headline)
                Spacer()
                let file = NodeNotes.file(for: address, in: model.store.tracksNotesDir)
                if FileManager.default.fileExists(atPath: file.path) {
                    Button("Open Notes File") { model.openFile(file) }.buttonStyle(.link)
                }
            }
            if entries.isEmpty {
                Text("No notes yet. Threads working here leave a handoff after each turn.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(entries.enumerated()), id: \.offset) { _, e in
                VStack(alignment: .leading, spacing: 2) {
                    Text([e.date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "", e.kind, e.source]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(e.body).font(.callout).textSelection(.enabled).lineLimit(8)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

/// Recent threads not filed under a track (Inbox): file them so they get their node's context.
struct UnfiledThreads: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let week = Date().addingTimeInterval(-7 * 86400)
        let list = model.threads.filter { !$0.archived && $0.trackNode == nil && $0.reportsTo == nil && $0.updatedAt > week
            && $0.id != model.captureThreadId }.sorted { $0.updatedAt > $1.updatedAt }
        if !model.tracks.isEmpty, !list.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Not filed under a track (\(list.count) this week)", systemImage: "tray.full").font(.headline)
                    Spacer()
                    Button("All Threads") { model.selection = .trackThreads }.buttonStyle(.link)
                }
                ForEach(list.prefix(6)) { t in
                    HStack {
                        Button(t.title) { model.selection = .thread(t.id) }.buttonStyle(.link).lineLimit(1)
                        Text(model.project(for: t)?.name ?? "Research").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Menu("File Under…") { FileUnderMenu(thread: t) }.menuStyle(.borderlessButton).fixedSize().controlSize(.small)
                    }
                }
            }
        }
    }
}

/// The Calendar page's recent threads (one per message): title, when, status. Click to open and continue it.
struct CalendarThreadsList: View {
    @Environment(AppModel.self) private var model
    var limit = 5
    @State private var showAll = false

    var body: some View {
        let all = model.calendarThreads
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Recent calendar threads").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Shared Memory") { model.openFile(model.store.loadCalendarMemoryURL()) }
                        .buttonStyle(.link).font(.caption)
                        .help("What every Calendar thread reads first: standing preferences, open follow-ups, recent decisions")
                }
                ForEach(all.prefix(showAll ? 20 : limit)) { t in
                    let st = model.threadStatus(t)
                    Button { model.selection = .thread(t.id) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: st.icon).foregroundStyle(st.label == "failed" ? Color.orange : st.label == "done" ? Color.secondary : Color.accentColor)
                                .frame(width: 16)
                            Text(t.title).lineLimit(1)
                            if t.isOnPhone { Image(systemName: "iphone").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Text(st.label).font(.caption).foregroundStyle(.secondary)
                            Text(t.createdAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.tertiary)
                                .frame(width: 90, alignment: .trailing)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open it; what you send there continues the same thread")
                }
                if all.count > limit {
                    Button(showAll ? "Fewer" : "All \(min(all.count, 20))") { showAll.toggle() }.buttonStyle(.link).font(.caption)
                }
            }
            .padding(.horizontal, 12)
        }
    }
}
