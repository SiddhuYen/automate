import SwiftUI
import AutomateCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let serviceProvider = ServiceProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            Snapshots.run(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--tracks-shots"), i + 1 < CommandLine.arguments.count {
            Snapshots.tracksReal(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]),
                                 addresses: Array(CommandLine.arguments[(i + 2)...]).filter { !$0.hasPrefix("-") })
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--today-shots"), i + 1 < CommandLine.arguments.count {
            let c = CommandLine.arguments.firstIndex(of: "--complete").flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
            Snapshots.todayReal(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]), complete: c)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--bids-dryrun"), i + 1 < CommandLine.arguments.count {
            BidsDryRun.run(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            return
        }
        if CommandLine.arguments.contains("--calchattest") {
            SelfTest.run(only: SelfTest.calendarChat)
            return
        }
        if CommandLine.arguments.contains("--bidstest") {
            SelfTest.run(only: SelfTest.bids)
            return
        }
        if CommandLine.arguments.contains("--imessagetest") {
            SelfTest.runIMessageReader()
            SelfTest.imessageKeyword()
            exit(SelfTest.failures == 0 ? 0 : 1)
        }
        if CommandLine.arguments.contains("--telegramtest") {
            TelegramTest.run()
            return
        }
        if CommandLine.arguments.contains("--keytest") {
            KeyTest.run()
            return
        }
        if CommandLine.arguments.contains("--suggest") {
            SelfTest.suggest()
            return
        }
        if CommandLine.arguments.contains("--selftest") {
            SelfTest.run()
            return
        }
        if CommandLine.arguments.contains("--coordtest") {
            SelfTest.run(only: SelfTest.coordinator)
            return
        }
        if CommandLine.arguments.contains("--accounttest") {
            SelfTest.run(only: SelfTest.accountSwitch)
            return
        }
        if CommandLine.arguments.contains("--fabletest") {
            SelfTest.run(only: SelfTest.fableLimit)
            return
        }
        if CommandLine.arguments.contains("--locallive") {
            SelfTest.run(only: SelfTest.localModelLive)
            return
        }
        if CommandLine.arguments.contains("--localtest") {
            SelfTest.run(only: SelfTest.localModel)
            return
        }
        if CommandLine.arguments.contains("--bgtest") {
            SelfTest.run(only: SelfTest.backgroundTasks)
            return
        }
        if CommandLine.arguments.contains("--morningtest") {
            SelfTest.run(only: SelfTest.tracksMorning)
            return
        }
        if CommandLine.arguments.contains("--todaytest") {
            SelfTest.run(only: SelfTest.today)
            return
        }
        if CommandLine.arguments.contains("--routertest") {
            SelfTest.run(only: SelfTest.router)
            return
        }
        if CommandLine.arguments.contains("--textcommandtest") {
            SelfTest.run(only: SelfTest.textCommands)
            return
        }
        if CommandLine.arguments.contains("--schedulertest") {
            SelfTest.run(only: SelfTest.scheduler)
            return
        }
        if CommandLine.arguments.contains("--evidencetest") {
            SelfTest.run(only: SelfTest.evidence)
            return
        }
        if CommandLine.arguments.contains("--capturetest") {
            SelfTest.run(only: SelfTest.capture)
            return
        }
        if CommandLine.arguments.contains("--architecttest") {
            SelfTest.run(only: SelfTest.trackArchitect)
            return
        }
        if CommandLine.arguments.contains("--trackedittest") {
            SelfTest.run(only: SelfTest.trackEdit)
            return
        }
        if CommandLine.arguments.contains("--trackchattest") {
            SelfTest.run(only: SelfTest.trackChat)
            return
        }
        if CommandLine.arguments.contains("--trackstest") {
            SelfTest.run(only: SelfTest.tracks)
            return
        }
        if CommandLine.arguments.contains("--remindertest") {
            SelfTest.run(only: SelfTest.reminders)
            return
        }
        if CommandLine.arguments.contains("--signintest") {
            SelfTest.run(only: SelfTest.signedOut)
            return
        }
        #endif
        // Spotlight lists both /Applications/Automate.app and the copy in build/. Two running at once each
        // keep their own threads in memory and overwrite each other's files, so only one may run.
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
               .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            other.activate()
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.servicesProvider = serviceProvider
        NSUpdateDynamicServices()
        AppModel.shared.bootstrap()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let action = AutomateURL.parse(url) else { continue }
            AppModel.shared.handle(action)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutdown()
    }

    // Closing the window keeps Automate running in the menu bar so loops keep firing.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct AutomateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        // Command-line tools threads run (`--lint-track <file>`, `--track-pattern`): answer and quit before any
        // window, data loading or the one-copy-at-a-time check.
        let args = CommandLine.arguments
        if let (output, code) = TrackLint.commandLine(args) {
            print(output)
            exit(code)
        }
        if let (output, code) = TrackSetCommand.commandLine(args, file: Store().tracksFile) {
            print(output)
            exit(code)
        }
        if let (output, code) = TrackChat.commandLine(args, store: Store(), stdin: {
            String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8)
        }) {
            print(output)
            exit(code)
        }
        // `--replan [track…] [--reason "…"]`: ask the running app to re-plan the day (track chats call it).
        if let i = args.firstIndex(of: "--replan") {
            let store = Store()
            let request = ReplanRequest.fromArguments(Array(args[(i + 1)...]))
            if store.saveReplanRequest(request) {
                print("Re-plan requested" + (request.tracks.isEmpty ? "" : " (\(request.tracks.joined(separator: ", ")))") + ". Automate re-plans within a minute; only goals that changed are asked again.")
                exit(0)
            }
            print("Couldn't write \(store.replanRequestFile.path)")
            exit(1)
        }
        if let text = TrackArchitect.commandLine(args) {
            print(text)
            exit(0)
        }
        _model = State(initialValue: AppModel.shared)
    }

    var body: some Scene {
        Window("Automate", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 920, minHeight: 580)
        }
        .commands { AutomateCommands(model: model) }

        MenuBarExtra {
            MenuBarView().environment(model)
        } label: {
            // The count of runs waiting for you sits next to the icon, so it's visible without opening the menu.
            if model.inbox.isEmpty {
                Image(systemName: "circle.hexagongrid")
            } else {
                HStack(spacing: 2) {
                    Image(systemName: "circle.hexagongrid.fill")
                    Text("\(model.inbox.count)")
                }
            }
        }

        Settings {
            SettingsView().environment(model)
        }

        Window("Usage", id: "usage") {
            UsageView().environment(model)
        }
        .windowResizability(.contentSize)
    }
}

struct AutomateCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Button("Usage…") { openWindow(id: "usage") }
                .keyboardShortcut("u", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .newItem) {
            Button("New Research Thread") { model.newThread(projectId: nil) }
                .keyboardShortcut("n")
            Button("Add Project…") { model.addProject() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("New Loop from Description…") { model.showLoopWizard = true }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Continue a Claude Code Session…") { model.showSessionImport = true }
                .keyboardShortcut("i", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .help) {
            Button("Automate Help") { model.showHelp = true }
                .keyboardShortcut("?", modifiers: .command)
        }
        CommandGroup(after: .sidebar) {
            Button("Go to…") { model.showPalette = true }
                .keyboardShortcut("k")
            Button("Calendar") { model.selection = .calendar }
                .keyboardShortcut("1")
            Button("Tracks") { model.openTrackId = nil; model.selection = .tracks }
                .keyboardShortcut("2")
            Button("Threads") { model.selection = .trackThreads }
                .keyboardShortcut("3")
            Button("Inbox") { model.selection = .inbox }
                .keyboardShortcut("4")
            Button("Unread") { model.selection = .unread }
                .keyboardShortcut("5")
            Button("Activity") { model.selection = .activity }
                .keyboardShortcut("6")
        }
    }
}
