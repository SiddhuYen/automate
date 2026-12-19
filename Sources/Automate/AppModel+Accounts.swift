import AppKit
import Foundation
import AutomateCore

extension AccountSwitch {
    /// What was saved last time. The first time, the main account starts with the usage readings Automate already had.
    static func loadSaved() -> AccountSwitch {
        if let d = AppDefaults.shared.data(forKey: "accountSwitch"),
           let s = try? JSONDecoder().decode(AccountSwitch.self, from: d) { return s }
        var s = AccountSwitch()
        if let d = AppDefaults.shared.data(forKey: "usage"), let u = try? JSONDecoder().decode([UsageWindow].self, from: d) {
            s.usage[.main] = u
        }
        return s
    }
}

/// The second Claude account: runs move to it when the main account's usage runs out (or passes the loop guard)
/// and come back once the main one's limit resets. See `ClaudeAccounts`.
extension AppModel {
    /// The second account's folder, if it's switched on in Settings.
    var secondAccountFolder: String? {
        guard settings.secondAccountOn, !settings.secondAccountFolder.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        return ClaudeAccounts.expand(settings.secondAccountFolder)
    }

    /// Switched on, set up, and signed in with a subscription (never a per-use API login: no spending money).
    var secondAccountReady: Bool {
        guard let folder = secondAccountFolder, let a = secondAuth else { return false }
        return a.loggedIn && a.usesSubscription && ClaudeAccounts.isSetUp(folder: folder)
    }

    func accountName(_ which: ClaudeAccounts.Which) -> String {
        switch which {
        case .main: return auth?.email.map { "your main account (\($0))" } ?? "your main account"
        case .second: return secondAuth?.email.map { "your second account (\($0))" } ?? "your second account"
        }
    }

    func saveAccountSwitch() {
        if let data = try? JSONEncoder().encode(accountSwitch) { AppDefaults.shared.set(data, forKey: "accountSwitch") }
    }

    /// Point new runs at the account in use, and show that account's usage.
    func applyActiveAccount() {
        if accountSwitch.active == .second && secondAccountFolder == nil { accountSwitch.active = .main }
        ClaudeAccounts.activeConfigDir = accountSwitch.active == .second ? secondAccountFolder : nil
        let u = accountSwitch.usage[accountSwitch.active] ?? []
        if u != usage { usage = u }
    }

    /// Move to whichever account is in better shape (main preferred). True if it switched.
    @discardableResult
    func chooseAccount(now: Date = Date()) -> Bool {
        let best = accountSwitch.best(secondReady: secondAccountReady, guardPercent: settings.usageGuardPercent, now: now)
        guard best != accountSwitch.active else { applyActiveAccount(); return false }
        let from = accountSwitch.active
        accountSwitch.active = best
        applyActiveAccount()
        if best == .second {
            banner = "\(accountName(from).capitalizedFirst) is out of usage (or near it), so threads and loops now use "
                + "\(accountName(.second)). Automate goes back once the main account's limit resets."
        } else if accountSwitch.level(.second, guardPercent: settings.usageGuardPercent, now: now) == 0 {
            banner = "Back on \(accountName(.main)): its usage limit has reset."
        } else {
            banner = "\(accountName(.second).capitalizedFirst) is out of usage (or near it), so Automate is back on \(accountName(.main))."
        }
        return true
    }

    /// Usage readings from a run: kept for the account it ran on; a "rejected" one means that account ran out.
    func noteUsage(_ windows: [UsageWindow], from session: ClaudeSession) {
        let which = session.account
        accountSwitch.note(windows, for: which)
        if which == accountSwitch.active {
            let u = accountSwitch.usage[which] ?? []
            if u != usage { usage = u }
        }
        chooseAccount()
    }

    /// A run failed. If that's because its account ran out of usage (or the second account's sign-in expired),
    /// note it and move to the other account. True if new runs now go to a different account than the failed one,
    /// so sending the message again makes sense.
    func switchAccountAfterFailure(_ session: ClaudeSession, errorText: String) -> Bool {
        // A Gemini (agy) run's failure isn't about either Claude account.
        if session.isAgy { return false }
        let which = session.account
        if which == .second, SignInHold.isSignInProblem(errorText) {
            secondAuth?.loggedIn = false
            chooseAccount()
            if accountSwitch.active == .main {
                banner = "Your second Claude account's sign-in expired, so Automate is back on the main one. "
                    + "Sign it in again in Settings → General → Second Claude account."
            }
            return accountSwitch.active != which
        }
        let saidSo = ClaudeAccounts.isLimitError(errorText)
        let ranOut = accountSwitch.level(which, guardPercent: 0) == 2
        guard saidSo || ranOut else { return false }
        if !accountSwitch.isOut(which) { accountSwitch.markOut(which) }
        chooseAccount()
        return accountSwitch.active != which
    }

    /// Threads the install script stopped mid-turn (RestartResume): tell each to carry on. A dispatched task's answer
    /// goes back to its coordinator as usual.
    func resumeAfterRestart() {
        for id in RestartResume.take(from: store.root) {
            guard let t = threads.first(where: { $0.id == id }) else { continue }
            send(RestartResume.note, in: id, reportTo: t.reportsTo, automatic: true)
        }
    }

    /// Who the second folder is signed in as (shown in Settings even while switched off).
    func refreshSecondAccount() {
        let folder = ClaudeAccounts.expand(settings.secondAccountFolder)
        guard let location = claude, !settings.secondAccountFolder.trimmingCharacters(in: .whitespaces).isEmpty,
              FileManager.default.fileExists(atPath: folder) else {
            secondAuth = nil
            chooseAccount()
            return
        }
        Task.detached {
            let a = ClaudeAuth.check(location, configDir: folder)
            await MainActor.run {
                let model = AppModel.shared
                model.secondAuth = a
                model.chooseAccount()
            }
        }
    }

    /// Create or repair the second account's folder. Returns an error to show, or nil.
    func setUpSecondAccount() -> String? {
        do {
            try ClaudeAccounts.setUp(folder: settings.secondAccountFolder)
            refreshSecondAccount()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Open Terminal signing the second folder in (the browser asks which Claude account).
    func signInSecondAccount() -> String? {
        guard let location = claude else { return "Couldn't find the claude command." }
        if let problem = setUpSecondAccount() { return problem }
        let command = ClaudeAccounts.signInCommand(folder: settings.secondAccountFolder, executable: location.executable)
        let script = """
            #!/bin/zsh
            export PATH=\(ClaudeAccounts.shellQuoteForScript(location.path))
            echo "Sign in with your SECOND Claude account (not your main one)."
            echo
            \(command)
            echo
            echo "Done. Close this window and press Check Again in Automate."
            """
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("automate-second-account-sign-in.command")
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            return error.localizedDescription
        }
        NSWorkspace.shared.open(file)
        return nil
    }
}

extension ClaudeAccounts {
    static func shellQuoteForScript(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
