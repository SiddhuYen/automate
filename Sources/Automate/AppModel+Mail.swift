import AppKit
import AutomateCore

/// The Email page's data: `mail/mail.json`, which the email-sorting loop and threads also write. Like tracks, it's
/// re-read whenever it changes on disk, and every change made on the page goes to a fresh read of the file.
extension AppModel {
    private func currentMailStamp() -> TracksStamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: store.mailFile.path) else { return nil }
        return TracksStamp(modified: a[.modificationDate] as? Date, size: (a[.size] as? NSNumber)?.intValue)
    }

    /// Re-read the board if it changed (or always, with `force`).
    func reloadMail(force: Bool = false) {
        let stamp = currentMailStamp()
        guard force || stamp != mailStamp else { return }
        mailStamp = stamp
        guard stamp != nil else {
            if mail != nil { mail = nil }
            mailError = nil
            return
        }
        do {
            let file = try MailBoard.load(store.mailFile)
            if mail != file { mail = file }
            mailError = nil
        } catch let e as MailBoard.ParseError {
            mailError = e.message
        } catch {
            mailError = error.localizedDescription
        }
        watchMail()
    }

    /// Change one thread's tag or state on disk, then show the result.
    func editMail(_ id: String, _ change: MailBoard.Change) {
        do {
            let file = try MailBoard.update(store.mailFile, id: id, change)
            mailStamp = currentMailStamp()
            watchMail()
            mail = file
        } catch MailBoard.EditError.notFound(let id) {
            banner = "Couldn't find \(id) in mail.json (it may have just been edited elsewhere)."
            reloadMail(force: true)
        } catch {
            banner = "Couldn't save mail.json: \(error.localizedDescription)"
            reloadMail(force: true)
        }
    }

    /// The loop that sorts new mail into the board (matched by name), if there is one.
    var mailSorterLoop: LoopDefinition? {
        loops.first { $0.name.localizedCaseInsensitiveContains("email board") }
    }

    /// Folder and file watchers (atomic writes replace the file, so the folder is watched too).
    private func watchMail() {
        if mailWatchers["dir"] == nil { mailWatchers["dir"] = mailWatcher(for: store.mailDir) }
        mailWatchers.removeValue(forKey: "file")?.cancel()
        mailWatchers["file"] = mailWatcher(for: store.mailFile)
    }

    private func mailWatcher(for url: URL) -> DispatchSourceFileSystemObject? {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated { self?.reloadMail() }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }
}
