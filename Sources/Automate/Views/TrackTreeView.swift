import AppKit
import SwiftUI
import AutomateCore

/// The Tree view of a level: the level at the left, each deeper level one column out, siblings top to bottom by
/// date. Anything that waits on (`after`) another node here forks out of that node on a dashed orange line.
struct TrackTreeView: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let path: [String]
    /// Show a node in Cards view (switches the mode and opens it there).
    let showInCards: ([String]) -> Void
    @AppStorage("treeShowDone") private var showDone = false
    @State private var collapsed: Set<[String]> = []
    /// The selected task (starts as the node another view jumped to).
    @State private var selection: [String]?

    static let cardWidth: CGFloat = 250
    static let cardHeight: CGFloat = 76
    static let columnGap: CGFloat = 54
    static let rowHeight: CGFloat = 86
    static let pad: CGFloat = 14

    var body: some View {
        let l = TrackTreeLayout.layout(track, under: path, in: model.tracks, includeDone: showDone, collapsed: collapsed)
        let width = CGFloat(l.columns) * Self.cardWidth + CGFloat(max(0, l.columns - 1)) * Self.columnGap + 40
        let height = CGFloat(max(1, l.rows) - 1) * Self.rowHeight + Self.cardHeight
        let open = l.nodes.dropFirst().filter { !$0.complete && !$0.node.isDropped }.count
        let forks = l.nodes.filter { $0.edge == .fork }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text("\(open) open" + (forks > 0 ? " · \(forks) waiting on another step" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                Legend()
                Spacer()
                if !collapsed.isEmpty {
                    Button("Expand All") { collapsed = [] }.controlSize(.small)
                }
                Toggle("Show done", isOn: $showDone).toggleStyle(.checkbox).controlSize(.small)
                    .help("Also show met and dropped parts (and what's under them)")
            }
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        Canvas { ctx, _ in Self.drawEdges(l, in: &ctx) }
                            .frame(width: width, height: height)
                        ForEach(l.nodes) { n in
                            TreeNodeCard(track: track, item: n, isRoot: n.path == path, selected: selection == n.path,
                                         showInCards: showInCards,
                                         select: { selection = selection == n.path ? nil : n.path },
                                         toggle: { if collapsed.contains(n.path) { collapsed.remove(n.path) } else { collapsed.insert(n.path) } })
                            .frame(width: Self.cardWidth, height: Self.cardHeight)
                            .offset(Self.origin(n))
                            .id(n.id)
                        }
                    }
                    .frame(width: width, height: height, alignment: .topLeading)
                    .padding(Self.pad)
                }
                .containerRelativeFrame(.vertical) { visible, _ in min(height + 2 * Self.pad + 2, max(380, visible - 70)) }
                .background(Color.secondary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                .onAppear {
                    guard let h = model.highlightTrackPath, l.node(h) != nil else { return }
                    selection = h
                    DispatchQueue.main.async { proxy.scrollTo(h.joined(separator: "/"), anchor: .center) }
                }
            }
        }
    }

    static func origin(_ n: TrackTreeLayout.Node) -> CGSize {
        CGSize(width: CGFloat(n.column) * (cardWidth + columnGap), height: CGFloat(n.row) * rowHeight)
    }

    /// Structural edges solid grey, forks dashed orange, each a bezier from the parent's right edge to the child's left.
    static func drawEdges(_ l: TrackTreeLayout.Layout, in ctx: inout GraphicsContext) {
        var at: [[String]: TrackTreeLayout.Node] = [:]
        for n in l.nodes { at[n.path] = n }
        for kind in [TrackTreeLayout.EdgeKind.structural, .fork] {
            for e in l.edges where e.kind == kind {
                guard let a = at[e.from], let b = at[e.to] else { continue }
                let pa = origin(a), pb = origin(b)
                let start = CGPoint(x: pa.width + cardWidth, y: pa.height + cardHeight / 2)
                let end = CGPoint(x: pb.width, y: pb.height + cardHeight / 2)
                let dx = max(24, (end.x - start.x) / 2)
                var path = Path()
                path.move(to: start)
                path.addCurve(to: end, control1: CGPoint(x: start.x + dx, y: start.y), control2: CGPoint(x: end.x - dx, y: end.y))
                if kind == .fork {
                    ctx.stroke(path, with: .color(.orange.opacity(0.85)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [5, 4]))
                    ctx.fill(Path(ellipseIn: CGRect(x: end.x - 3.5, y: end.y - 3.5, width: 7, height: 7)), with: .color(.orange))
                } else {
                    ctx.stroke(path, with: .color(.gray.opacity(0.45)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                }
            }
        }
    }
}

private struct Legend: View {
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Capsule().fill(Color.gray.opacity(0.6)).frame(width: 18, height: 2)
                Text("part of")
            }
            HStack(spacing: 4) {
                Path { p in p.move(to: CGPoint(x: 0, y: 1)); p.addLine(to: CGPoint(x: 18, y: 1)) }
                    .stroke(Color.orange, style: StrokeStyle(lineWidth: 1.6, dash: [4, 3]))
                    .frame(width: 18, height: 2)
                Text("waits on")
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .help("A grey line goes from a goal to its parts. A dashed orange line goes from a step to what waits on it (its `after`).")
    }
}

/// One node in the Tree: owner color, title, date, state, a goal's %, and where a fork really belongs.
struct TreeNodeCard: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let item: TrackTreeLayout.Node
    let isRoot: Bool
    let selected: Bool
    let showInCards: ([String]) -> Void
    let select: () -> Void
    let toggle: () -> Void
    @State private var hovering = false

    static func ownerColor(_ owner: String) -> Color { owner == "claude" ? .purple : owner == "draft" ? .teal : .gray }

    var body: some View {
        let n = item.node
        let tint = model.trackTint(track)
        let color = n.isTask ? Self.ownerColor(n.owner) : tint
        let dim = item.complete || n.isDropped
        HStack(spacing: 0) {
            Rectangle().fill(color.opacity(dim ? 0.4 : 0.9)).frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if item.complete {
                        Image(systemName: n.doneBy == "verified" ? "checkmark.seal.fill" : "checkmark.circle.fill")
                            .foregroundStyle(.green).font(.caption)
                    } else if n.isCheckable, !isRoot {
                        DoneCheck(node: n) { model.setDone(!n.done, track: track.id, path: item.path) }.font(.caption)
                    }
                    Text(isRoot && item.path.isEmpty ? track.name : n.title)
                        .font(.callout.weight(n.isTask ? .regular : .semibold))
                        .lineLimit(2)
                        .strikethrough(n.isDropped, color: .secondary)
                        .foregroundStyle(dim ? Color.secondary : Color.primary)
                    Spacer(minLength: 0)
                    if item.hasChildren, !isRoot {
                        Button(action: toggle) {
                            Image(systemName: item.collapsed ? "chevron.right" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .frame(width: 14, height: 14)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(item.collapsed ? "Show its \(item.hiddenCount) hidden" : "Fold away what's to the right of it")
                    }
                }
                HStack(spacing: 6) {
                    if let d = item.dateText {
                        DueLabel(due: d, done: dim)
                            .help(n.isTask || n.due == d ? "Due \(d)" : "Its earliest open part is due \(d)")
                    } else {
                        Text("no date").font(.caption).foregroundStyle(.tertiary)
                    }
                    if !n.isTask {
                        Text("\(Int((item.progress * 100).rounded()))%")
                            .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(tint)
                    }
                    if n.isDropped {
                        StatusBadge(status: .dropped, hold: nil)
                    } else if !item.complete, n.status != .open || shownHold != nil {
                        StatusBadge(status: n.status, hold: shownHold)
                    }
                    if item.collapsed {
                        Text("+\(item.hiddenCount)").font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5).background(Color.secondary.opacity(0.15), in: Capsule())
                    }
                }
                if let caption {
                    Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .background(color.opacity(hovering ? 0.12 : 0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .strokeBorder(selected ? Color.accentColor : item.edge == .fork ? Color.orange.opacity(0.5) : Color.secondary.opacity(0.22),
                          lineWidth: selected ? 2 : 1))
        .opacity(dim ? 0.55 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .onTapGesture { open() }
        .help(helpText)
        .contextMenu {
            if n.isTask { TaskMenuItems(track: track, path: item.path, task: n) }
            if !n.isTask, !isRoot { Button("Open") { model.openTrackLevel(track.id, item.path) } }
            Button("New Thread on This") { model.startNodeThread(track: track, path: item.path) }
            if !isRoot { Button("Show in Cards") { showInCards(item.path) } }
            if !isRoot {
                Divider()
                NodeMenuItems(track: track, path: item.path, node: n)
            }
            Divider()
            NodeEditMenuItems(track: track, path: item.path, node: n)
        }
    }

    /// Its hold, except "waits on X" when the fork line already shows X.
    private var shownHold: Hold? {
        if case .blocked? = item.hold, item.edge == .fork, item.waits.allSatisfy(\.done), item.alsoWaitsOn.isEmpty { return nil }
        return item.hold
    }

    /// "in: Interview prep · also waits on Draft email · waits on Research: Lab says yes"
    private var caption: String? {
        var parts: [String] = []
        if let p = item.structuralParent { parts.append("in: " + p) }
        if !item.alsoWaitsOn.isEmpty { parts.append("also waits on " + item.alsoWaitsOn.joined(separator: ", ")) }
        parts += item.waits.filter { !$0.done }.map(\.label)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var helpText: String {
        var lines = [item.node.title]
        if let why = item.node.why { lines.append(why) }
        if let c = caption { lines.append(c) }
        let done = item.waits.filter(\.done).map(\.label)
        if !done.isEmpty { lines.append(done.joined(separator: ", ") + " (done)") }
        if let h = item.hold, !item.complete { lines.append(h.label) }
        lines.append(item.node.isTask ? "Click to select" : isRoot ? "This level" : "Click to open this goal")
        return lines.joined(separator: "\n")
    }

    /// A goal opens its level (the tree re-roots there); a task is selected in place.
    private func open() {
        if isRoot { return }
        if item.node.isTask {
            select()
        } else {
            model.openTrackLevel(track.id, item.path)
        }
    }
}
