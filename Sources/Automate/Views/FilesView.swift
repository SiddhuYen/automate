import AppKit
import Quartz
import SwiftUI
import AutomateCore

/// A project's "Files" page: everything in its folder that isn't a thread (reports, notes, exports, images),
/// newest first, with the selected one shown on the right.
struct ProjectFilesView: View {
    @Environment(AppModel.self) private var model
    let projectId: UUID
    @State private var entries: [ProjectFiles.Entry] = []
    @State private var loaded = false
    @State private var query = ""
    @State private var showAll = false
    /// nil = every folder; "" = only files at the top of the project.
    @State private var folder: String?
    @State private var selected: ProjectFiles.Entry.ID?

    var body: some View {
        if let project = model.projects.first(where: { $0.id == projectId }) {
            HSplitView {
                list(project).frame(minWidth: 240, idealWidth: 300, maxWidth: 420)
                Group {
                    if let entry = entries.first(where: { $0.id == selected }) {
                        FileView(url: entry.url, subtitle: entry.relativePath)
                    } else {
                        Text(loaded ? "Select a file" : "Looking through \(project.name)…")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle("\(project.name) Files")
            .task(id: project.path) {
                while !Task.isCancelled {
                    await reload(project)
                    try? await Task.sleep(for: .seconds(20))
                }
            }
        }
    }

    private var shown: [ProjectFiles.Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return entries.filter {
            (showAll || $0.isDocument) && (folder == nil || ($0.topFolder ?? "") == folder)
                && (q.isEmpty || $0.relativePath.localizedCaseInsensitiveContains(q))
        }
    }

    private func list(_ project: Project) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                TextField("Search files", text: $query).textFieldStyle(.roundedBorder)
                Picker("Folder", selection: $folder) {
                    Text("All Folders").tag(String?.none)
                    Divider()
                    Text("Top of Project").tag(String?.some(""))
                    ForEach(Set(entries.compactMap(\.topFolder)).sorted(), id: \.self) { name in
                        Text(name).tag(String?.some(name))
                    }
                }
                .labelsHidden()
                Picker("Show", selection: $showAll) {
                    Text("Documents").tag(false)
                    Text("All Files").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Documents: reports, notes, PDFs, spreadsheets, images. All Files adds code and data.")
            }
            .padding(10)
            Divider()
            let rows = shown
            if loaded && rows.isEmpty {
                Text(query.isEmpty ? (showAll ? "No files yet." : "No documents yet.") : "No matches.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(rows, selection: $selected) { entry in
                    FileRow(entry: entry)
                        .tag(entry.id)
                        .contextMenu {
                            Button("Open in New Window") { model.openFile(entry.url) }
                            Button("Open with Default App") { NSWorkspace.shared.open(entry.url) }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                            Button("Copy Path") { copyToPasteboard(entry.url.path) }
                        }
                }
                .listStyle(.inset)
            }
            Divider()
            HStack {
                Text("\(rows.count) \(rows.count == 1 ? "file" : "files")").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.open(project.url) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func reload(_ project: Project) async {
        // Other projects inside this folder (a repo inside a workspace) have their own Files page.
        let root = project.url
        let nested = model.projects.filter { $0.id != project.id && $0.url.path.hasPrefix(root.path + "/") }.map(\.url)
        let found = await Task.detached(priority: .utility) { ProjectFiles.list(root: root, excluding: nested) }.value
        if found != entries { entries = found }
        loaded = true
        if selected == nil { selected = shown.first?.id }
    }
}

private struct FileRow: View {
    let entry: ProjectFiles.Entry

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path))
                .resizable()
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                let folder = (entry.relativePath as NSString).deletingLastPathComponent
                Text((folder.isEmpty ? "" : folder + " · ") + entry.modified.formatted(.relative(presentation: .named)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.vertical, 1)
    }
}

/// One file, readable inside Automate: markdown rendered (with clickable paths), text and tables as text,
/// everything else (PDF, images, Office files…) through Quick Look. Reloads when the file changes.
struct FileView: View {
    @Environment(AppModel.self) private var model
    let url: URL
    var subtitle: String?
    @State private var modified: Date?
    @State private var version = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content.id(version)
        }
        .task(id: url) {
            while !Task.isCancelled {
                let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if m != modified {
                    if modified != nil { version += 1 }
                    modified = m
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(subtitle ?? (url.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .textSelection(.enabled)
            }
            Spacer()
            if let modified {
                Text("Updated \(modified.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Open") { NSWorkspace.shared.open(url) }
                .help("Open with the default app for this kind of file")
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                Image(systemName: "folder")
            }
            .help("Show in Finder")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var content: some View {
        let ext = url.pathExtension.lowercased()
        if !FileManager.default.fileExists(atPath: url.path) {
            Text("This file isn't there any more.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if ["md", "markdown"].contains(ext), let text = FilePreview.load(url) {
            ScrollView {
                MarkdownText(text)
                    .environment(\.markdownBaseFolder, url.deletingLastPathComponent())
                    .environment(\.markdownFallbackFolder, projectRoot)
                    .frame(maxWidth: 820, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity)
            }
        } else if Self.textExtensions.contains(ext) || (ext.isEmpty && FilePreview.load(url) != nil) {
            ScrollView { FilePreview(url: url).padding(16) }
        } else {
            QuickLookView(url: url)
        }
    }

    /// The project folder this file is in (the deepest one), for paths written from the project root.
    private var projectRoot: URL? {
        let path = url.standardizedFileURL.path
        return model.projects.map(\.url).filter { path.hasPrefix($0.standardizedFileURL.path + "/") }
            .max { $0.path.count < $1.path.count }
    }

    /// Shown as text here; anything else goes through Quick Look.
    static let textExtensions: Set<String> = [
        "txt", "csv", "tsv", "json", "jsonl", "log", "yaml", "yml", "toml", "ini", "cfg", "conf", "xml",
        "swift", "py", "js", "ts", "tsx", "jsx", "sh", "zsh", "rb", "go", "rs", "c", "h", "cpp", "hpp", "m",
        "java", "kt", "css", "scss", "sql", "env", "gitignore", "ino",
    ]
}

/// Quick Look's preview (PDF, images, Office files, video…).
struct QuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? URL) != url { view.previewItem = url as NSURL }
    }
}

/// Files opened from a link in a reply get their own window, so the thread stays where it was.
@MainActor
enum FileWindows {
    private static var windows: [String: NSWindow] = [:]

    static func open(_ url: URL, model: AppModel) {
        let key = url.standardizedFileURL.path
        if let w = windows[key] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let host = NSHostingController(rootView: FileView(url: url).environment(model).frame(minWidth: 480, minHeight: 360))
        let w = NSWindow(contentViewController: host)
        w.title = url.lastPathComponent
        w.representedURL = url
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 820, height: 760))
        w.setFrameAutosaveName("AutomateFileWindow")
        if let main = NSApp.mainWindow, windows.isEmpty {
            w.setFrameTopLeftPoint(NSPoint(x: main.frame.minX + 40, y: main.frame.maxY - 40))
        } else {
            w.cascadeTopLeft(from: NSApp.keyWindow?.frame.origin ?? .zero)
        }
        windows[key] = w
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated { windows[key] = nil }
        }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
