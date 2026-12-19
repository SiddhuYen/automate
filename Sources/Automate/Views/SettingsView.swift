import SwiftUI
import AutomateCore

struct SettingsView: View {
    @State private var tab = SettingsTab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            LoopSettingsView()
                .tabItem { Label("Loops", systemImage: "arrow.triangle.2.circlepath") }
                .tag(SettingsTab.loops)
            MessagingSettingsView()
                .tabItem { Label("Messaging", systemImage: "message") }
                .tag(SettingsTab.messaging)
            ConnectionsSettingsView()
                .tabItem { Label("Connections", systemImage: "puzzlepiece.extension") }
                .tag(SettingsTab.connections)
            AccessSettingsView(tab: $tab)
                .tabItem { Label("Access", systemImage: "lock.shield") }
                .tag(SettingsTab.access)
        }
        .frame(width: 580, height: 660)
    }
}

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model

    /// Minutes after midnight as a time picker.
    private func minuteBinding(_ key: WritableKeyPath<AppSettings, Int>) -> Binding<Date> {
        Binding(get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(model.settings[keyPath: key]) * 60) },
                set: { d in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                    model.settings[keyPath: key] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                })
    }
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginError: String?
    @State private var notificationStatus = "Checking…"

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Claude") {
                LabeledContent("Detected") {
                    if model.isLocatingClaude {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(model.detectedClaude?.executable ?? "Not found")
                            .textSelection(.enabled)
                            .foregroundStyle(model.detectedClaude == nil ? Color.red : Color.primary)
                    }
                }
                TextField("Path override", text: $model.settings.claudeExecutableOverride,
                          prompt: Text("Leave empty to auto-detect"))
                LabeledContent("Account") {
                    if let a = model.auth {
                        if !a.loggedIn {
                            Text("Not signed in").foregroundStyle(Color.red)
                        } else if a.usesSubscription {
                            Text("Signed in · \(a.plan.map { $0.capitalized + " plan" } ?? "subscription") (no per-use charges)")
                        } else {
                            Text("\(a.method): billed per use").foregroundStyle(Color.orange)
                        }
                    } else {
                        Text("Unknown").foregroundStyle(.secondary)
                    }
                }
                Button("Detect Again") { model.locateClaude() }
                Text("Automate runs your logged-in Claude Code CLI, so everything uses your Claude subscription. In Terminal, run `claude` once and sign in with your Max account (`/login`).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SecondAccountSection()

            Section("New threads") {
                Picker("Model", selection: $model.settings.defaultModel) {
                    ModelPickerItems(current: model.settings.defaultModel)
                }
                Picker("Effort", selection: $model.settings.defaultEffort) {
                    ForEach(ComposerView.efforts, id: \.self) { Text($0).tag($0) }
                }
                Picker("Permissions", selection: $model.settings.defaultPermission) {
                    ForEach(PermissionMode.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Notify when a thread finishes while Automate is in the background",
                       isOn: $model.settings.notifyWhenThreadFinishesInBackground)
                Toggle("Show replies word by word as Claude writes them", isOn: $model.settings.streamReplies)
                Toggle("Return sends (Shift-Return for a new line)", isOn: $model.settings.returnSends)
                Toggle("Let Claude set up loops and reminders when you ask in a thread", isOn: $model.settings.threadsCanMakeLoops)
                Toggle("New project threads work on their own git branch", isOn: $model.settings.worktreeByDefault)
                    .help("Each thread gets a git worktree under .claude/worktrees, so parallel threads never edit the same files.")
                Toggle("⌃⌥Space opens Quick Ask from any app", isOn: $model.settings.quickAskHotKey)
                    .onChange(of: model.settings.quickAskHotKey) { _, on in QuickAsk.shared.setEnabled(on) }
            }

            Section("Tracks") {
                Toggle("Threads and loops keep your tracks up to date on their own", isOn: $model.settings.tracksAutoUpdate)
                    .help("They check off tasks they finish or you say you did, and add new due dates and next steps to tracks.json.")
                Toggle("Plan my tasks into free calendar time", isOn: $model.settings.effortEstimates)
                    .help("Estimates for your tasks over 30 min (guessed from titles when missing), planned blocks, and warnings when a goal's work doesn't fit before its due date. Reads your Google Calendar every 3 hours.")
                HStack {
                    DatePicker("Plan between", selection: minuteBinding(\.scheduleDayStart), displayedComponents: .hourAndMinute)
                    DatePicker("and", selection: minuteBinding(\.scheduleDayEnd), displayedComponents: .hourAndMinute)
                }
                .disabled(!model.settings.effortEstimates)
                HStack {
                    DatePicker("Fri/Sat nights", selection: minuteBinding(\.scheduleWeekendStart), displayedComponents: .hourAndMinute)
                    DatePicker("to", selection: minuteBinding(\.scheduleWeekendEnd), displayedComponents: .hourAndMinute)
                }
                .disabled(!model.settings.effortEstimates)
                .help("A later planning window on Friday and Saturday")
                Toggle("Plan each day bottom-up (every goal and track bids for the day)", isOn: $model.settings.bidPlanning)
                    .disabled(!model.settings.effortEstimates)
                    .help("Once a day and on Re-plan: haiku runs for the goals, sonnet for the tracks and the calendar. Only goals that changed are asked again. Turn off to use the simple rule-based planner.")
                if model.settings.bidPlanning {
                    DatePicker("Daily re-plan at", selection: minuteBinding(\.replanMinute), displayedComponents: .hourAndMinute)
                        .disabled(!model.settings.effortEstimates)
                }
                Toggle("Offer to free a calendar block when its task is done early", isOn: $model.settings.offerFreeSlot)
                    .help("Only for blocks Automate made, and only when you click \"Free this slot\" on Today. Your own events are never changed.")
                Toggle("Weekly review on Sundays (what moved, what stalled, what's at risk)", isOn: $model.settings.weeklyReview)
                Picker("Calendar blocks Automate comes up with", selection: $model.settings.calendarMode) {
                    Text("Suggest them for me to approve").tag(Captures.CalendarMode.suggest)
                    Text("Put them on my calendar").tag(Captures.CalendarMode.auto)
                }
                .help("Prep time and work sessions. Events you state yourself (\"class tmrw at 3\") are always added.")
                Toggle("Evening check-in: \"What did you finish today?\"", isOn: $model.settings.eveningCheckin)
                    .help("A text with today's blocks and dues that are still open. Your reply checks things off and reschedules what slipped. Skipped when nothing was planned.")
                if model.settings.eveningCheckin {
                    HStack {
                        DatePicker("at", selection: minuteBinding(\.eveningMinute), displayedComponents: .hourAndMinute)
                        ForEach(Array(zip(1...7, ["S", "M", "T", "W", "T", "F", "S"])), id: \.0) { d, label in
                            Toggle(label, isOn: Binding(get: { model.settings.eveningDays.contains(d) },
                                                        set: { on in if on { model.settings.eveningDays.insert(d) } else { model.settings.eveningDays.remove(d) } }))
                                .toggleStyle(.button).controlSize(.small)
                        }
                    }
                }
                Stepper("Follow up on a sent email after \(model.settings.followUpDays) days without a reply",
                        value: $model.settings.followUpDays, in: 2...21)
                Toggle("Text me what's due each morning", isOn: $model.settings.tracksMorningText)
                DatePicker("Morning text at", selection: Binding(
                    get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(model.settings.tracksMorningMinute) * 60) },
                    set: { d in
                        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                        model.settings.tracksMorningMinute = (c.hour ?? 9) * 60 + (c.minute ?? 45)
                    }), displayedComponents: .hourAndMinute)
                    .disabled(!model.settings.tracksMorningText)
                Text("Built from tracks.json without running Claude: what's overdue, what's due today, and tasks Claude can start in one click. Skipped when there's nothing; sent once a day, or later that morning if the Mac was asleep (not after 3 PM). \(model.tracksFileExists ? "" : "No tracks file yet.")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("About you") {
                TextField("Your name", text: $model.settings.userName, prompt: Text("the user"))
                Text("What Automate's built-in prompts (Inbox, tracks, calendar planner) call you. Empty = \"the user\".")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $model.settings.customInstructions)
                    .font(.body)
                    .frame(minHeight: 60, maxHeight: 120)
                Text("Standing instructions for every thread and loop, e.g. \"I'm a CS student. Keep answers short. Use Python unless I say otherwise.\"")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Notifications") {
                LabeledContent("Status") {
                    Text(notificationStatus).foregroundStyle(notificationStatus.hasPrefix("On") ? Color.primary : Color.orange)
                }
                HStack {
                    Button("Send Test Notification") {
                        Notifier.shared.post(title: "Automate", body: "Notifications work. Loops will reach you here.",
                                             targetId: "", needsApproval: false)
                    }
                    Button("Open Notification Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            .task { notificationStatus = await Notifier.shared.statusText() }

            Section("Startup") {
                Toggle("Open Automate at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        do {
                            try LaunchAtLogin.set(newValue)
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            launchAtLogin = LaunchAtLogin.isEnabled
                        }
                    }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(Color.red)
                }
                Text("With this on, loops set to run on launch start when you log in. Automate also listens for wake and unlock.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .modifier(SettingsFormStyle())
    }
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if !model.inbox.isEmpty {
            Text("Waiting for you")
            ForEach(model.inbox) { run in
                Menu("\(run.approvalNumber.map { "#\($0) " } ?? "")\(run.loopName)") {
                    Button("Approve") { model.approve(runId: run.id) }
                    Button("Skip") { model.skip(runId: run.id) }
                    Divider()
                    Button("View…") { open(.run(run.id)) }
                }
            }
            Divider()
        }
        Text(model.runningLoopCount == 0 ? "No loops running" : "\(model.runningLoopCount) loop(s) running")
        if model.runningLoopCount > 0 {
            Button("Stop All Loops") {
                for run in model.runs where run.status == .running { model.cancel(runId: run.id) }
            }
        }
        if !model.runningThreadIds.isEmpty {
            Text("\(model.runningThreadIds.count) thread(s) working")
        }
        if let week = model.usage.first(where: { $0.name == "seven_day" }) {
            Text("Usage: \(Int((week.utilization * 100).rounded()))% of 7-day limit")
        }
        Button("Usage…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "usage")
        }
        if model.pausedUntil != nil {
            Button("Resume Loops") { model.pauseLoops(until: nil) }
        } else {
            Menu("Pause Loops") {
                Button("For 1 Hour") { model.pauseLoops(until: Date().addingTimeInterval(3600)) }
                Button("For 4 Hours") { model.pauseLoops(until: Date().addingTimeInterval(4 * 3600)) }
                Button("Until Tomorrow Morning") {
                    let cal = Calendar.current
                    let tomorrow = cal.date(byAdding: .day, value: 1, to: Date())!
                    model.pauseLoops(until: cal.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow))
                }
                Button("Until I Resume") { model.pauseLoops(until: .distantFuture) }
            }
        }
        if let held = model.loopsHeldReason { Text(held) }
        Menu("Run Loop") {
            ForEach(model.loops) { loop in
                Button(loop.name) { model.runNow(loop) }
                    .disabled(model.isRunning(loopId: loop.id))
            }
        }
        Button("Quick Ask…  ⌃⌥Space") { QuickAsk.shared.show() }
        Button("New Research Thread") {
            model.newThread(projectId: nil)
            open(nil)
        }
        Divider()
        Button("Open Automate") { open(nil) }
        SettingsLink { Text("Settings…") }
        Divider()
        Button("Quit Automate") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func open(_ item: SidebarItem?) {
        if let item { model.selection = item }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Grouped forms, except in snapshots (grouped forms don't draw offscreen).
struct SettingsFormStyle: ViewModifier {
    @Environment(\.plainForms) private var plain
    func body(content: Content) -> some View {
        if plain { content.formStyle(.columns) } else { content.formStyle(.grouped) }
    }
}

private struct PlainFormsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var plainForms: Bool {
        get { self[PlainFormsKey.self] }
        set { self[PlainFormsKey.self] = newValue }
    }
}

struct LoopSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Loops") {
                Stepper("Run up to \(model.settings.maxConcurrentLoops) loops at once",
                        value: $model.settings.maxConcurrentLoops, in: 1...6)
                Picker("Hold loops when usage reaches", selection: $model.settings.usageGuardPercent) {
                    Text("Never").tag(0)
                    ForEach([75, 85, 90, 95], id: \.self) { Text("\($0)% of a limit").tag($0) }
                }
                Text("Saves what's left of your Claude limits for you. Run Now still works. Runs that came due while loops were held are skipped, not all run at once.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Open Loops Folder") { NSWorkspace.shared.open(model.store.loopsDir) }
                    Button("Open Data Folder") { NSWorkspace.shared.open(model.store.root) }
                    Button("Back Up Data…") { model.backUpData() }
                        .help("A zip of your loops, notes, threads, runs and memory (without your bot token)")
                }
            }

            Section("Links & Shortcuts") {
                Text("`automate://ask?text=…`, `automate://run/<loop>`, `automate://open/inbox` and `automate://quick-ask` work from Shortcuts, Raycast, Alfred or `open` in Terminal.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("automate://ask links send the message right away", isOn: $model.settings.urlsMaySend)
                Text("Off: a link opens a new thread with the message filled in, and you press Send. Keep it off unless you need hands-free Shortcuts, since any web page can open these links.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        }
        .modifier(SettingsFormStyle())
    }
}

/// Settings → General → Second Claude account: a second subscription (say a school one) that threads and loops move
/// to when the main account runs out of usage, and back when its limit resets.
struct SecondAccountSection: View {
    @Environment(AppModel.self) private var model
    @State private var problem: String?

    var body: some View {
        @Bindable var model = model
        Section("Second Claude account") {
            Toggle("Use a second account when this one runs out", isOn: $model.settings.secondAccountOn)
                .onChange(of: model.settings.secondAccountOn) { _, on in
                    if on { problem = model.setUpSecondAccount() } else { model.chooseAccount() }
                }
            TextField("Folder", text: $model.settings.secondAccountFolder, prompt: Text(ClaudeAccounts.defaultFolder))
                .onSubmit { model.refreshSecondAccount() }
            LabeledContent("Signed in") {
                if let a = model.secondAuth {
                    if !a.loggedIn {
                        Text("Not yet").foregroundStyle(Color.orange)
                    } else if !a.usesSubscription {
                        Text("\(a.method): billed per use, so Automate won't use it").foregroundStyle(Color.red)
                    } else {
                        Text([a.email, a.orgName, a.plan.map { $0.capitalized + " plan" }].compactMap { $0 }.joined(separator: " · "))
                            .textSelection(.enabled)
                    }
                } else {
                    Text("Not set up").foregroundStyle(.secondary)
                }
            }
            LabeledContent("Now using") {
                let active = model.accountSwitch.active
                VStack(alignment: .trailing, spacing: 2) {
                    Text(model.accountName(active))
                    ForEach(ClaudeAccounts.Which.allCases, id: \.self) { which in
                        if let until = model.accountSwitch.outUntil[which], until > Date() {
                            Text("\(which == .main ? "Main" : "Second") ran out; usable again \(until.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            HStack {
                Button("Sign In…") { problem = model.signInSecondAccount() }
                Button("Check Again") { problem = model.setUpSecondAccount() }
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(Color.red)
            }
            Text("Sign In opens Terminal and your browser: pick the other account there. The folder shares this Mac's Claude Code conversations, settings, skills and plugins with the main one, so a thread carries on where it was. Claude.ai connectors (Gmail, Calendar) belong to each account: connect them on claude.ai while signed in to the second one if loops need them. Automate moves to it when the main account runs out of usage (or passes the \"Hold loops\" percent in Loops), and back when the main limit resets.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
