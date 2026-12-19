import SwiftUI
import AutomateCore

/// Every usage limit Claude has reported (Automate → Usage…, ⌘⇧U, or the menu-bar menu).
/// The sidebar only shows the 7-day one.
struct UsageView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.secondAccountFolder != nil {
                Text("Limits of \(model.accountName(model.accountSwitch.active)), the account Automate is using now.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.usage.isEmpty {
                Text("No usage reported yet. Claude reports it with each reply, so it shows up after the next thread or loop runs.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(model.usage) { w in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(w.label).font(.headline)
                            if w.status == "rejected" {
                                Text("limit reached").font(.caption).foregroundStyle(.red)
                            } else if w.status == "allowed_warning" {
                                Text("close to limit").font(.caption).foregroundStyle(.orange)
                            }
                            Spacer()
                            Text("\(Int((w.utilization * 100).rounded()))%").monospacedDigit()
                        }
                        ProgressView(value: min(max(w.utilization, 0), 1))
                            .tint(UsageMeter.tint(w.utilization))
                        Text(details(w)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("These are the limits Claude sent with recent replies. Claude doesn't report every limit on every reply, so a reading can be a little old (see \u{201C}updated\u{201D}).")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 380, alignment: .topLeading)
    }

    private func details(_ w: UsageWindow) -> String {
        var parts: [String] = []
        if let r = w.resetsAt { parts.append("Resets \(r.formatted(date: .abbreviated, time: .shortened))") }
        if let u = w.updatedAt { parts.append("updated \(u.formatted(.relative(presentation: .named)))") }
        return parts.joined(separator: " · ")
    }
}
