import SizeBergCore
import SwiftUI

/// The one thing SizeBerg lets you set: auto cleanup, with what it deleted lately.
struct SettingsView: View {
    let watcher: DiskWatcher

    var body: some View {
        @Bindable var watcher = watcher
        Form {
            Section {
                Toggle(AutoCleanupWords.toggle, isOn: $watcher.autoCleanup)
                Text(AutoCleanupWords.scope)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Recent runs") {
                let runs = AutoCleanup.runs(in: watcher.autoCleanupLog, within: AutoCleanup.keepTime)
                if runs.isEmpty {
                    let days = Int(AutoCleanup.keepTime / DiskHistory.day)
                    Text(watcher.autoCleanup ? "Nothing deleted yet. Runs that delete something show here for \(days) days." : "Runs show here for \(days) days once auto cleanup is on.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(runs, id: \.date) { run in
                        RunRow(run: run)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .frame(minHeight: 360, maxHeight: 640)
    }
}

/// One auto cleanup: when, what came back, what went, and what could not.
private struct RunRow: View {
    let run: AutoCleanup.Run

    var body: some View {
        DisclosureGroup {
            // Two items or failures can share a name, like worktrees of the same name in two repositories.
            ForEach(run.items.indices, id: \.self) { index in
                let item = run.items[index]
                Text(item.name)
                    .help(item.path)
            }
            ForEach(run.failures.indices, id: \.self) { index in
                let failure = run.failures[index]
                Text("\(failure.name): \(failure.reason)")
                    .foregroundStyle(GroupReport.localWorkColor)
            }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(run.date.formatted(date: .abbreviated, time: .shortened))
                Spacer()
                Text(summary)
                    .monospacedDigit()
                    .foregroundStyle(run.failures.isEmpty ? Color.secondary : GroupReport.localWorkColor)
            }
        }
    }

    private var summary: String {
        var parts: [String] = []
        if !run.items.isEmpty {
            parts.append("got back \(bytes(run.bytes)) · \(run.items.count) \(run.items.count == 1 ? "item" : "items")")
        }
        if !run.failures.isEmpty {
            parts.append("\(run.failures.count) failed")
        }
        return parts.joined(separator: " · ")
    }
}

/// The same words in the menu bar and in Settings.
enum AutoCleanupWords {
    static let toggle = "Clean up safe leftovers every hour"
    static let scope = "Worktrees whose commits are all on a branch, and agent scratch unchanged for 2 days. Never local work, ignored files like .env, or anything in use."
}
