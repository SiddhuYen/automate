import SwiftUI
import AutomateCore

/// Reminders threads set ("let's do this after break"). Each is texted to your phone as "URGENT: …" when due.
struct RemindersView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let upcoming = model.upcomingReminders
        let sent = model.reminders.filter { $0.sentAt != nil }.sorted { ($0.sentAt ?? .distantPast) > ($1.sentAt ?? .distantPast) }
        Group {
            if upcoming.isEmpty && sent.isEmpty {
                ContentUnavailableView("No reminders", systemImage: "bell.slash",
                                       description: Text("Tell a thread \"let's do this after break\" or \"remind me in 3 hours\". It sets a reminder, and Automate texts it to your phone as URGENT when it's time."))
            } else {
                List {
                    if !upcoming.isEmpty {
                        Section("Coming up") {
                            ForEach(upcoming) { r in row(r, sent: false) }
                        }
                    }
                    if !sent.isEmpty {
                        Section("Sent (last 7 days)") {
                            ForEach(sent) { r in row(r, sent: true) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Reminders")
        .navigationSubtitle(model.messaging.isAnyChannelOn ? "Texted to your phone as URGENT" : "No phone channel is on: Mac notifications only")
    }

    private func row(_ r: Reminder, sent: Bool) -> some View {
        let thread = r.threadId.flatMap { id in model.threads.first { $0.id == id } }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: sent ? "bell" : "bell.badge").foregroundStyle(sent ? Color.secondary : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.text).textSelection(.enabled)
                HStack(spacing: 6) {
                    Text(sent ? "Sent \(AppModel.reminderTime(r.sentAt ?? r.due))" : AppModel.reminderTime(r.due))
                        .monospacedDigit()
                    if !sent { Text("·"); Text(r.due, style: .relative) }
                    if let thread {
                        Text("·")
                        Button(thread.title) { model.selection = .thread(thread.id) }
                            .buttonStyle(.link)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.cancelReminder(r.id) } label: {
                Image(systemName: sent ? "trash" : "xmark.circle.fill")
                    .accessibilityLabel(sent ? "Remove" : "Cancel reminder")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(sent ? "Remove from the list" : "Cancel this reminder")
        }
        .padding(.vertical, 3)
    }
}
