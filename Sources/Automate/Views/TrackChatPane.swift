import SwiftUI
import AutomateCore

/// The track chat, docked beside the Tracks page: a coordinator thread filed under this track or goal. It re-plans
/// and reorganizes the track through `--track-edit`; each change shows in the transcript as a card with Undo.
struct TrackChatPane: View {
    @Environment(AppModel.self) private var model
    let threadId: UUID

    var body: some View {
        if let thread = model.threads.first(where: { $0.id == threadId }) {
            VStack(spacing: 0) {
                TrackChatHeader(thread: thread)
                Divider()
                if thread.items.isEmpty {
                    TrackChatHint(thread: thread)
                } else {
                    TranscriptView(items: thread.items, isRunning: model.runningThreadIds.contains(threadId))
                        .environment(\.markdownBaseFolder, model.workingDirectory(for: thread))
                }
                Divider()
                ComposerView(threadId: threadId, compact: true)
            }
            .background(Color(nsColor: .textBackgroundColor).opacity(0.35))
        } else {
            ContentUnavailableView("Chat closed", systemImage: "bubble.left.and.bubble.right")
                .onAppear { model.closeTrackChat() }
        }
    }
}

struct TrackChatHeader: View {
    @Environment(AppModel.self) private var model
    let thread: ChatThread

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right.fill").foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Chat").font(.headline)
                Text(model.nodeLabel(thread.trackNode, short: false) ?? thread.title)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if thread.isOnPhone {
                Image(systemName: "iphone").foregroundStyle(.secondary).help("You texted this chat in the last day")
            }
            Button { model.selection = .thread(thread.id) } label: { Image(systemName: "arrow.up.forward.square") }
                .buttonStyle(.borderless)
                .help("Open as a full thread")
            Button { model.closeTrackChat() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Close the chat (it's kept: the Chat button reopens it)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// An empty chat: what it can do, with a few starters built from the node's own tasks.
struct TrackChatHint: View {
    @Environment(AppModel.self) private var model
    let thread: ChatThread

    var body: some View {
        let starters = self.starters
        VStack(alignment: .leading, spacing: 12) {
            Text("Re-plan this by talking").font(.title3.weight(.semibold))
            Text("Move dues, drop or reorder tasks, add goals, check things off, start work sessions. Every change shows here with Undo, and the tree updates as it goes.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(starters, id: \.self) { s in
                Button { model.drafts[thread.id] = s } label: {
                    Text(s).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
            }
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var starters: [String] {
        guard let a = thread.trackNode.flatMap(NodeAddress.init), let track = model.tracks.track(for: a) else { return [] }
        let open = Tracks.openItems(track, in: model.tracks, includeHeld: false)
            .filter { a.contains(NodeAddress(track: track.id, path: $0.path)) }
        var out: [String] = []
        if let first = open.first { out.append("Push “\(first.title)” to next week") }
        if open.count > 1 { out.append("Do “\(open[1].title)” before “\(open[0].title)”") }
        out.append("What should I do next, and what can you start?")
        out.append("This is too much this week: what can I drop?")
        return out
    }
}

/// One `--track-edit` result: structural changes as a card, small ones as a row; both with Undo.
struct TrackChangeCard: View {
    @Environment(AppModel.self) private var model
    let change: TrackChange
    @State private var confirming = false

    var body: some View {
        let tint: Color = change.status == .rolledBack ? .orange : change.status == .undone ? .secondary : .accentColor
        Group {
            if change.structural || change.status != .applied {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: icon).foregroundStyle(tint)
                        Text(headline).font(.callout.weight(.semibold))
                        Spacer(minLength: 4)
                        trailing
                    }
                    ForEach(Array(change.lines.enumerated()), id: \.offset) { _, line in
                        Text("• " + line).font(.callout)
                            .strikethrough(change.status != .applied, color: .secondary)
                            .foregroundStyle(change.status == .applied ? .primary : .secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let problems = change.problems, !problems.isEmpty {
                        ForEach(Array(problems.prefix(4).enumerated()), id: \.offset) { _, p in
                            Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(10)
                .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(tint.opacity(0.25), lineWidth: 1))
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: icon).foregroundStyle(tint)
                    Text(change.lines.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    trailing
                }
                .padding(.horizontal, 4)
            }
        }
        .alert("Undo this change?", isPresented: $confirming) {
            Button("Undo Anyway", role: .destructive) { model.undoTrackChange(change) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The track changed after this edit. Undo puts the whole track back as it was before it, so later changes to it are undone too.")
        }
    }

    @ViewBuilder private var trailing: some View {
        switch change.status {
        case .applied:
            Button("Undo") {
                if model.trackChangeIsCurrent(change) { model.undoTrackChange(change) } else { confirming = true }
            }
            .controlSize(.small)
            .help("Put the track back as it was before this change")
        case .undone:
            Text("Undone").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .help(change.undoneBy.map { "Undone by \($0)" } ?? "Undone")
        case .rolledBack:
            Text("Not applied").font(.caption.weight(.medium)).foregroundStyle(.orange)
        }
    }

    private var icon: String {
        switch change.status {
        case .rolledBack: return "exclamationmark.triangle.fill"
        case .undone: return "arrow.uturn.backward.circle"
        case .applied: return change.structural ? "square.stack.3d.up.fill" : "checkmark.circle"
        }
    }

    private var headline: String {
        switch change.status {
        case .rolledBack: return "Not applied: it would break the track"
        case .undone: return "Undone"
        case .applied: return "Changed the track"
        }
    }
}

/// "Chat" on a level's header: opens (or makes) this node's chat beside the page.
struct TrackChatButton: View {
    @Environment(AppModel.self) private var model
    let address: NodeAddress

    var body: some View {
        let open = model.trackChatId.flatMap { id in model.threads.first { $0.id == id } }?.trackNode == address.description
        Button {
            if open { model.closeTrackChat() } else { model.openTrackChat(address) }
        } label: {
            Label("Chat", systemImage: open ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
        }
        .help(open ? "Close the chat" : "Chat with this \(address.path.isEmpty ? "track" : "goal"): re-plan and reorganize it by talking")
    }
}
