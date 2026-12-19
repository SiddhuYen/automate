import SwiftUI
import AutomateCore

/// The email board: what needs you (reply, to do, still in Drafts), what you're waiting on, and every thread filed
/// under its track. Right-click a thread to retag it or change its state; double-click opens it in Outlook/Gmail.
struct EmailBoardView: View {
    @Environment(AppModel.self) private var model
    @State private var mode: Mode = .focus

    enum Mode: String, CaseIterable, Identifiable {
        case focus = "Needs you"
        case byThread = "By thread"
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if let file = model.mail {
                switch mode {
                case .focus: focus(file)
                case .byThread: byThread(file)
                }
            } else if let error = model.mailError {
                ContentUnavailableView("Can't read the email board", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else {
                ContentUnavailableView("No email board yet", systemImage: "envelope",
                                       description: Text("Ask a thread to set one up. It lives in \(model.store.mailFile.path)."))
            }
        }
        .navigationTitle("Email")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ToolbarItemGroup {
                if let loop = model.mailSorterLoop {
                    Button { model.runNow(loop) } label: { Label("Sort new mail", systemImage: "arrow.triangle.2.circlepath") }
                        .help("Run \"\(loop.name)\" now: file mail that arrived since its last run")
                }
                Button { NSWorkspace.shared.open(model.store.mailDir) } label: { Label("Open folder", systemImage: "folder") }
                    .help("Show mail.json in Finder")
            }
        }
        .onAppear { model.reloadMail() }
    }

    private var subtitle: String {
        guard let file = model.mail else { return "" }
        var parts = ["\(MailBoard.needsYou(file, tracks: model.tracks).count) need you"]
        if let since = file.coveredSince { parts.append("since \(since)") }
        if let u = file.updated { parts.append("updated \(Self.short(u))") }
        return parts.joined(separator: " · ")
    }

    // MARK: Views

    private func focus(_ file: MailBoard.File) -> some View {
        // Mail filed under a parked track (research while it's parked) drops out of the lists that need you and
        // waits, faded, at the bottom.
        let all = file.sorted
        let parked = all.filter { MailBoard.isParked($0.tag, tracks: model.tracks) && ($0.state.needsYou || $0.state == .waiting) }
        let parkedIds = Set(parked.map(\.id))
        let sorted = all.filter { !parkedIds.contains($0.id) }
        let needs = sorted.filter { $0.state.needsYou }
        let waiting = sorted.filter { $0.state == .waiting }
        let untagged = sorted.filter { $0.tag == nil && !$0.state.needsYou && $0.state != .waiting && $0.state != .done }
        return List {
            Section("Needs you (\(needs.count))") {
                if needs.isEmpty { Text("Nothing. Nice.").foregroundStyle(.secondary) }
                ForEach(needs) { row($0, file: file, showTag: true) }
            }
            if !untagged.isEmpty {
                Section("Not filed yet (\(untagged.count))") {
                    ForEach(untagged) { row($0, file: file, showTag: false) }
                }
            }
            Section("Waiting on them (\(waiting.count))") {
                ForEach(waiting) { row($0, file: file, showTag: true) }
            }
            if !parked.isEmpty {
                Section {
                    ForEach(parked) { row($0, file: file, showTag: true).opacity(0.45) }
                } header: {
                    Text("On parked tracks (\(parked.count))")
                        .help("Filed under a track that's parked on the Tracks page. Unpark the track to bring them back.")
                }
            }
        }
    }

    private func byThread(_ file: MailBoard.File) -> some View {
        List {
            ForEach(MailBoard.sections(file, tracks: model.tracks)) { section in
                Section {
                    ForEach(section.groups) { group in
                        if !group.title.isEmpty {
                            Text(group.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 4)
                                .contextMenu { showInTracks(group.address) }
                        }
                        ForEach(group.threads) { row($0, file: file, showTag: false) }
                    }
                    .opacity(section.parked ? 0.45 : 1)
                } header: {
                    HStack {
                        Text(section.title)
                        if section.parked {
                            Text("parked").foregroundStyle(.secondary)
                        } else if section.needsYouCount > 0 {
                            Text("\(section.needsYouCount) open").foregroundStyle(.red)
                        }
                    }
                }
            }
        }
    }

    private func row(_ t: MailBoard.Thread, file: MailBoard.File, showTag: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StatePill(state: t.state)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(t.subject).fontWeight(.medium).lineLimit(2)
                    if !t.account.isEmpty && t.account != file.primaryAccount {
                        Text(t.account).font(.caption2).foregroundStyle(.secondary)
                            .padding(.horizontal, 4).overlay(RoundedRectangle(cornerRadius: 3).stroke(.quaternary))
                    }
                }
                HStack(spacing: 6) {
                    Text([t.with, Self.day(t.last)].filter { !$0.isEmpty }.joined(separator: " · "))
                    if showTag {
                        Text(tagTitle(t.tag, file: file))
                            .padding(.horizontal, 5)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if !t.next.isEmpty {
                    Text(t.next).font(.callout).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            Text(t.id).font(.caption2.monospaced()).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if let url = t.link { NSWorkspace.shared.open(url) } }
        .contextMenu { menu(t, file: file) }
        .opacity(t.state == .done || t.state == .fyi ? 0.75 : 1)
    }

    @ViewBuilder private func menu(_ t: MailBoard.Thread, file: MailBoard.File) -> some View {
        if let url = t.link {
            Button(t.account == "gmail" ? "Open in Gmail" : "Open in Outlook") { NSWorkspace.shared.open(url) }
            Divider()
        }
        Menu("State") {
            ForEach(MailBoard.State.allCases, id: \.self) { s in
                Button { model.editMail(t.id, .init(state: s)) } label: {
                    if s == t.state { Label(s.label, systemImage: "checkmark") } else { Text(s.label) }
                }
            }
        }
        Menu("File under") {
            Button("Untagged") { model.editMail(t.id, .init(tag: .some(nil))) }
            if !file.customThreads.isEmpty {
                Menu("Other threads") {
                    ForEach(file.customThreads, id: \.key) { c in
                        Button(c.title) { model.editMail(t.id, .init(tag: .some(c.key))) }
                    }
                }
            }
            Divider()
            ForEach(MailBoard.tagTargets(tracks: model.tracks), id: \.track.id) { target in
                Menu(target.track.name) {
                    Button(target.track.name) { model.editMail(t.id, .init(tag: .some(target.track.id))) }
                    ForEach(target.nodes, id: \.address) { n in
                        Button(String(repeating: "    ", count: n.depth) + n.title) {
                            model.editMail(t.id, .init(tag: .some(n.address)))
                        }
                    }
                }
            }
        }
        if let tag = t.tag { showInTracks(tag) }
        Divider()
        Button("Copy id \(t.id)") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(t.id, forType: .string)
        }
    }

    @ViewBuilder private func showInTracks(_ address: String) -> some View {
        if let r = MailBoard.resolve(address, tracks: model.tracks) {
            Button("Show in Tracks") { model.openNode(r) }
        }
    }

    private func tagTitle(_ tag: String?, file: MailBoard.File) -> String {
        guard let tag else { return "untagged" }
        if let c = file.title(forCustom: tag) { return c }
        if let a = MailBoard.resolve(tag, tracks: model.tracks).flatMap(NodeAddress.init), let n = model.tracks.node(at: a) {
            let track = model.tracks.track(for: a)?.name ?? a.track
            let name = a.path.isEmpty ? track : "\(track) › \(n.title)"
            return model.tracks.track(for: a)?.group == "parked" ? name + " (parked)" : name
        }
        return tag
    }

    static func day(_ ymd: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: ymd) else { return ymd }
        if Calendar.current.isDateInToday(d) { return "today" }
        if Calendar.current.isDateInYesterday(d) { return "yesterday" }
        f.dateFormat = "EEE M/d"
        return f.string(from: d)
    }

    static func short(_ iso: String) -> String {
        let f = ISO8601DateFormatter()
        guard let d = f.date(from: iso) else { return String(iso.prefix(16)).replacingOccurrences(of: "T", with: " ") }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

private struct StatePill: View {
    let state: MailBoard.State

    var body: some View {
        Text(state.label)
            .font(.caption2.weight(.semibold))
            .frame(width: 66)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private var color: Color {
        switch state {
        case .reply: .red
        case .todo: .orange
        case .draft: .purple
        case .waiting: .blue
        case .fyi: .secondary
        case .done: .green
        }
    }
}
