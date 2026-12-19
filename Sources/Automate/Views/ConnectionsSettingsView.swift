import SwiftUI
import AutomateCore

/// Settings → Connections: claude.ai connectors, MCP servers (Claude Code's user config) and web APIs.
struct ConnectionsSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showAddServer = false
    @State private var editingAPI: APIConnection?
    @State private var confirmRemove: MCPEntry?

    private var c: ConnectionsModel { model.connections }

    var body: some View {
        Form {
            Section {
                if c.entries.isEmpty {
                    HStack {
                        if c.loading { ProgressView().controlSize(.small); Text("Checking servers…") }
                        else { Text("No servers or connectors found.").foregroundStyle(.secondary) }
                    }
                }
                ForEach(c.entries) { entry in
                    MCPEntryRow(entry: entry, removable: c.userServers.contains(entry.name),
                                busy: c.busy.contains(entry.name),
                                autoAllowed: Binding(get: { c.isAutoAllowed(entry.name) },
                                                     set: { c.setAutoAllowed(entry.name, $0) }),
                                onSignIn: { c.signIn(entry) },
                                onRemove: { confirmRemove = entry })
                }
                if let msg = c.message {
                    Text(msg).font(.caption).foregroundStyle(c.messageIsError ? Color.red : Color.secondary)
                        .textSelection(.enabled)
                }
                HStack {
                    Button("Add MCP Server…") { showAddServer = true }
                    Button("Add claude.ai Connector…") { open("https://claude.ai/settings/connectors") }
                    Spacer()
                    if c.loading && !c.entries.isEmpty { ProgressView().controlSize(.small) }
                    Button("Check Again") { c.refresh() }.disabled(c.loading)
                }
            } header: {
                Text("Connectors & MCP servers")
            } footer: {
                Text("Every thread and loop gets these. Servers you add here go into Claude Code's own config (user scope), so they also work in `claude` in Terminal. Connectors (Gmail, Slack, …) come from your claude.ai account: add them there, then Check Again; Sign In fixes \"needs authentication\". \"Ask first\" off = threads use that server's tools without a permission check; loops follow their own allowed_tools.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if c.apis.isEmpty {
                    Text("No APIs yet. Add one with its base URL and key, and Claude can call it with curl.")
                        .foregroundStyle(.secondary)
                }
                ForEach(c.apis) { api in
                    HStack(alignment: .firstTextBaseline) {
                        Toggle("", isOn: Binding(get: { api.enabled }, set: { c.setEnabled(api, $0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(api.name)
                            Text("\(api.baseURL) · $\(api.keyVariable)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Edit…") { editingAPI = api }
                    }
                }
                Button("Add API…") { editingAPI = APIConnection() }
            } header: {
                Text("APIs")
            } footer: {
                Text("Switched-on APIs go to every thread and loop as environment variables (AUTOMATE_API_<NAME>_URL and _KEY), with a note telling Claude how to call them and never to print the key. Keys are kept in Automate's owner-only secrets file.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            CanvasSection()
        }
        .modifier(SettingsFormStyle())
        .onAppear {
            c.ensureLoaded()
            if c.lastChecked == nil || Date().timeIntervalSince(c.lastChecked!) > 300 { c.refresh() }
        }
        .sheet(isPresented: $showAddServer) { AddMCPServerSheet() }
        .sheet(item: $editingAPI) { api in APIEditSheet(api: api, isNew: !c.apis.contains { $0.id == api.id }) }
        .confirmationDialog("Remove \(confirmRemove?.name ?? "")?", isPresented: Binding(
            get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("Remove", role: .destructive) { if let e = confirmRemove { c.remove(e) }; confirmRemove = nil }
        } message: {
            Text("It's taken out of Claude Code's user config, so Terminal `claude` loses it too.")
        }
    }

    private func open(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }
}

/// Settings → Connections → Canvas: the school's Canvas address and the access token (kept in ~/.config/canvas-token).
private struct CanvasSection: View {
    @Environment(AppModel.self) private var model
    @State private var site = ""
    @State private var token = ""
    @State private var saved: Date?
    @State private var result: String?
    @State private var resultIsError = false
    @State private var testing = false
    @State private var loaded = false

    private var c: ConnectionsModel { model.connections }
    private var siteChanged: Bool {
        CanvasConnection.normalizedSite(site) != c.canvasSite && !(site.trimmingCharacters(in: .whitespaces).isEmpty && c.canvasSite == nil)
    }

    var body: some View {
        Section {
            TextField("School's Canvas", text: $site, prompt: Text("https://canvas.yourschool.edu"))
                .onSubmit { save() }
            LabeledContent("Token") {
                if let saved {
                    Text("Saved \(saved.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.secondary)
                } else {
                    Text("None yet").foregroundStyle(.orange)
                }
            }
            SecureField(saved == nil ? "Paste token" : "Replace token", text: $token,
                        prompt: Text(saved == nil ? "paste the token" : "paste a new one to replace it"))
                .onSubmit { save() }
            Toggle("Threads and loops can use it (read-only)", isOn: Binding(get: { c.canvasForThreads },
                                                                           set: { c.setCanvasForThreads($0) }))
                .disabled(c.canvasSite == nil)
            if let result {
                Text(result).font(.caption).foregroundStyle(resultIsError ? Color.red : Color.secondary)
                    .textSelection(.enabled)
            }
            HStack {
                Button("Get a Token…") {
                    if let s = CanvasConnection.normalizedSite(site), let u = CanvasConnection.tokenPage(site: s) {
                        NSWorkspace.shared.open(u)
                    } else {
                        show("Enter your school's Canvas address first.", error: true)
                    }
                }
                .help("Opens Canvas → Account → Settings. Under Approved Integrations, press + New Access Token.")
                Button(testing ? "Testing…" : "Test") { test() }
                    .disabled(testing || (saved == nil && token.isEmpty))
                Spacer()
                Button("Save") { save() }
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !siteChanged)
            }
        } header: {
            Text("Canvas")
        } footer: {
            Text("The token is saved in ~/.config/canvas-token, readable only by you; a canvas.sh script reads the same file. Automate uses it, read-only, to check off Canvas tasks on the Tracks page and spot new assignments. Make one in Canvas under Account → Settings → + New Access Token; when it expires, paste the new one here. With the switch on, threads and loops get it as $AUTOMATE_API_CANVAS_KEY and are told to only read.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            c.ensureLoaded()
            site = c.canvasSite ?? ""
            saved = CanvasConnection.tokenSaved()
        }
    }

    private func save() {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = c.saveCanvas(site: site, token: t.isEmpty ? nil : t) {
            show(problem, error: true)
            return
        }
        site = c.canvasSite ?? ""
        token = ""
        saved = CanvasConnection.tokenSaved()
        if !t.isEmpty { test() } else { show("Saved.") }
    }

    private func test() {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = t.isEmpty ? CanvasConnection.readToken() : t
        testing = true
        result = nil
        Task {
            let line = await c.testCanvas(site: site, token: key)
            testing = false
            show(line, error: !line.hasPrefix("Works"))
        }
    }

    private func show(_ text: String, error: Bool = false) {
        result = text
        resultIsError = error
    }
}

private struct MCPEntryRow: View {
    let entry: MCPEntry
    let removable: Bool
    let busy: Bool
    @Binding var autoAllowed: Bool
    let onSignIn: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).help(entry.statusText)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.displayName)
                    Text(kindLabel).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.15), in: Capsule()).foregroundStyle(.secondary)
                }
                Text(entry.status == .connected ? entry.target : "\(entry.statusText.prefix(90)) · \(entry.target)")
                    .font(.caption).foregroundStyle(entry.status == .connected ? Color.secondary : color)
                    .lineLimit(1).truncationMode(.middle).help(entry.target)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if entry.status == .needsAuth || entry.status == .failed && entry.target.hasPrefix("http") {
                Button("Sign In") { onSignIn() }.disabled(busy)
            }
            Toggle("Ask first", isOn: Binding(get: { !autoAllowed }, set: { autoAllowed = !$0 }))
                .toggleStyle(.checkbox).controlSize(.small)
                .help("Off: threads use this server's tools (\(entry.toolPrefix)__*) without a permission check.")
            if removable {
                Button { onRemove() } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).disabled(busy).help("Remove from Claude Code's config")
            }
        }
    }

    private var kindLabel: String {
        switch entry.kind { case .connector: return "claude.ai"; case .plugin: return "plugin"; case .server: return "server" }
    }
    private var icon: String {
        switch entry.status {
        case .connected: return "checkmark.circle.fill"
        case .needsAuth: return "key.fill"
        case .pending: return "pause.circle"
        case .failed: return "xmark.circle.fill"
        case .unknown: return "questionmark.circle"
        }
    }
    private var color: Color {
        switch entry.status {
        case .connected: return .green
        case .needsAuth, .pending: return .orange
        case .failed: return .red
        case .unknown: return .secondary
        }
    }
}

/// Add an MCP server by form or by pasting its JSON config.
struct AddMCPServerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0
    @State private var draft = MCPServerDraft()
    @State private var pasted = ""
    @State private var error: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add MCP Server").font(.headline)
            Picker("", selection: $mode) {
                Text("Fill In").tag(0)
                Text("Paste JSON").tag(1)
            }.pickerStyle(.segmented).labelsHidden()

            Form {
                TextField("Name", text: $draft.name, prompt: Text(mode == 0 ? "e.g. github" : "only needed for a single server"))
                if mode == 0 {
                    Picker("Type", selection: $draft.transport) {
                        Text("Command on this Mac (stdio)").tag(MCPServerDraft.Transport.stdio)
                        Text("Remote URL (HTTP)").tag(MCPServerDraft.Transport.http)
                        Text("Remote URL (SSE, older)").tag(MCPServerDraft.Transport.sse)
                    }
                    if draft.transport == .stdio {
                        TextField("Command", text: $draft.command, prompt: Text("npx -y @modelcontextprotocol/server-github"))
                        TextField("Arguments", text: $draft.arguments, prompt: Text("optional, e.g. --port 3000"))
                        LabeledContent("Environment") {
                            TextEditor(text: $draft.environment).font(.system(.body, design: .monospaced))
                                .frame(height: 70).overlay(alignment: .topLeading) {
                                    if draft.environment.isEmpty {
                                        Text("GITHUB_TOKEN=ghp_…  (one per line)").foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
                                    }
                                }
                        }
                    } else {
                        TextField("URL", text: $draft.url, prompt: Text("https://mcp.example.com/mcp"))
                        LabeledContent("Headers") {
                            TextEditor(text: $draft.headers).font(.system(.body, design: .monospaced))
                                .frame(height: 70).overlay(alignment: .topLeading) {
                                    if draft.headers.isEmpty {
                                        Text("Authorization: Bearer …  (optional, one per line)").foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
                                    }
                                }
                        }
                        Text("Servers that use OAuth need no headers: add it, then press Sign In next to it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    TextEditor(text: $pasted).font(.system(.body, design: .monospaced)).frame(height: 180)
                    Text("Paste a config from a README or Claude Desktop: {\"mcpServers\": {…}}, several servers by name, or one server object ({\"command\": …} / {\"url\": …}).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.columns)

            if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Text("Values you type (tokens, keys) are saved in Claude Code's config, ~/.claude.json.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(working ? "Adding…" : "Add") { add() }
                    .keyboardShortcut(.defaultAction).disabled(working)
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    private func add() {
        let servers: [(name: String, json: String)]
        if mode == 0 {
            if let p = draft.problem { error = p; return }
            servers = [(draft.name.trimmingCharacters(in: .whitespaces), draft.json())]
        } else {
            switch MCPPaste.parse(pasted, fallbackName: draft.name) {
            case .success(let s): servers = s
            case .failure(let e): error = e.description; return
            }
        }
        let taken = Set(model.connections.entries.map(\.name))
        if let dup = servers.first(where: { taken.contains($0.name) }) {
            error = "There's already a server named \(dup.name). Remove it first or pick another name."
            return
        }
        working = true
        error = nil
        Task {
            let problem = await model.connections.add(servers)
            working = false
            if let problem { error = problem } else { dismiss() }
        }
    }
}

struct APIEditSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var api: APIConnection
    let isNew: Bool
    @State private var key = ""
    @State private var keyEdited = false
    @State private var result: String?
    @State private var error: String?
    @State private var testing = false
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "Add API" : "Edit \(api.name)").font(.headline)
            Form {
                TextField("Name", text: $api.name, prompt: Text("e.g. OpenWeather"))
                TextField("Base URL", text: $api.baseURL, prompt: Text("https://api.example.com/v1"))
                Picker("Key goes in", selection: $api.auth) {
                    ForEach(APIConnection.Auth.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if api.auth == .header {
                    TextField("Header name", text: $api.authName, prompt: Text("X-API-Key"))
                } else if api.auth == .query {
                    TextField("Parameter name", text: $api.authName, prompt: Text("api_key"))
                }
                if api.auth != .none {
                    SecureField("Key", text: Binding(get: { key }, set: { key = $0; keyEdited = true }),
                                prompt: Text(isNew ? "paste the key" : "unchanged"))
                }
                LabeledContent("Notes for Claude") {
                    TextEditor(text: $api.notes).frame(height: 90)
                        .overlay(alignment: .topLeading) {
                            if api.notes.isEmpty {
                                Text("What it's for, useful endpoints, a docs link…").foregroundStyle(.tertiary)
                                    .padding(.leading, 5).allowsHitTesting(false)
                            }
                        }
                }
                Toggle("Threads and loops can use it", isOn: $api.enabled)
                if api.problem == nil {
                    Text("Claude sees: \(api.usage)").font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .formStyle(.columns)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            if let result { Text(result).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                if !isNew {
                    Button("Delete…", role: .destructive) { confirmDelete = true }
                }
                Button(testing ? "Testing…" : "Test") { test() }.disabled(testing || api.problem != nil)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .confirmationDialog("Delete \(api.name)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.connections.deleteAPI(api); dismiss() }
        } message: { Text("Its key is removed from the secrets file too.") }
    }

    private var currentKey: String { keyEdited ? key : model.connections.key(for: api) }

    private func save() {
        if let p = api.problem { error = p; return }
        if model.connections.apis.contains(where: { $0.id != api.id && $0.slug == api.slug }) {
            error = "Another API already uses \(api.keyVariable); pick a different name."
            return
        }
        model.connections.saveAPI(api, key: keyEdited ? key : nil)
        dismiss()
    }

    private func test() {
        testing = true
        result = nil
        let a = api
        let k = currentKey
        Task {
            result = await model.connections.test(a, key: k)
            testing = false
        }
    }
}
