import AppKit
import SizeBergCore
import SwiftUI
import UserNotifications

/// Keeps an eye on the disk while SizeBerg runs. Reading free space costs nothing, so it happens often;
/// scans are rare and run as a separate low-priority process. They also run with the window open, since
/// a window left behind other apps for days would otherwise stop them.
@MainActor
@Observable
final class DiskWatcher {
    static let checkInterval: TimeInterval = 5 * 60
    /// How soon a scan that failed is tried again.
    static let retryInterval: TimeInterval = 60 * 60

    /// Nil until the first reading. Reading it can take a while on a busy disk, so it never happens on the main thread.
    private(set) var volume: VolumeInfo?

    private let model: ScanModel
    private var watch = DiskWatch()
    private var timer: Timer?
    /// A scan that fails leaves the report old, and must not be retried on every check.
    private var lastScanAttempt = Date.distantPast
    /// A warning asked for a scan that could not start yet, for example under an open cleanup sheet.
    private var scanWanted = false
    private var volumeReading: Task<Void, Never>?

    static let autoCleanupKey = "autoCleanup"
    /// Off until someone turns it on: it deletes without asking.
    var autoCleanup: Bool = UserDefaults.standard.bool(forKey: DiskWatcher.autoCleanupKey) {
        didSet {
            UserDefaults.standard.set(autoCleanup, forKey: Self.autoCleanupKey)
            if autoCleanup {
                check()
            } else {
                autoCleanupWaitsForScan = false
            }
        }
    }
    private(set) var autoCleanupLog = AutoCleanup.loadLog()
    private var lastAutoCleanup = Date.distantPast
    /// Auto cleanup works from a fresh report, so it waits for the scan it asked for.
    private var autoCleanupWaitsForScan = false

    init(model: ScanModel) {
        self.model = model
        model.scanFinished = { [weak self] previous, report in
            MainActor.assumeIsolated { self?.scanFinished(previous: previous, report: report) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        // Lets macOS line this wake-up up with others.
        timer?.tolerance = 60
        Task { await self.readVolume() }
        // Late enough for the window to be up at a normal launch, so its own scan with progress runs instead.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.check() }
    }

    var isLow: Bool {
        (volume?.availableShare ?? 1) < DiskWatch.lowShare
    }

    var iconState: IcebergIcon.State {
        if isLow { return .almostFull }
        return (volume?.availableShare ?? 1) < DiskWatch.tightShare ? .tight : .roomy
    }

    /// A minimized window or a hidden app still counts: `isVisible` is false for both.
    static var windowIsOpen: Bool {
        NSApp.windows.contains { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized || NSApp.isHidden) }
    }

    /// The main window, not Settings: with only Settings open, opening SizeBerg should still bring it back.
    static var mainWindowIsOpen: Bool {
        NSApp.windows.contains { window in
            window.canBecomeMain && !window.isSettings && (window.isVisible || window.isMiniaturized || NSApp.isHidden)
        }
    }

    func scanNow() {
        if Self.windowIsOpen {
            model.scan()
        } else {
            scanInBackground()
        }
    }

    /// A check that comes while a reading is still running waits for it: a second reading would add more
    /// work on a disk that is already slow, and could finish first and be replaced by the older one.
    private func readVolume() async {
        if let reading = volumeReading {
            await reading.value
            return
        }
        let reading = Task {
            volume = await Task.detached(priority: .utility) { VolumeInfo.current() }.value
        }
        volumeReading = reading
        await reading.value
        volumeReading = nil
    }

    private func check() {
        Task {
            await readVolume()
            evaluate()
        }
    }

    private func evaluate() {
        guard let volume else { return }
        let events = watch.record(freeBytes: volume.availableBytes, totalBytes: volume.totalBytes)
        events.forEach(warn)
        if !events.isEmpty {
            scanWanted = true
        }
        // A scan would replace the report under an open cleanup sheet.
        guard model.cleanup == nil, Date().timeIntervalSince(lastScanAttempt) > Self.checkInterval else { return }
        if autoCleanup, !model.isBusy, Date().timeIntervalSince(lastAutoCleanup) > AutoCleanup.interval {
            lastAutoCleanup = Date()
            // A fresh report is good enough: every item is checked again right before it goes.
            if model.reportAge < ScanModel.freshFor {
                runAutoCleanup()
            } else {
                autoCleanupWaitsForScan = true
                scanInBackground()
            }
            return
        }
        let retryIsDue = Date().timeIntervalSince(lastScanAttempt) > Self.retryInterval
        if scanWanted || (model.reportAge > DiskWatch.scanInterval && retryIsDue) {
            scanInBackground()
        }
    }

    private func scanInBackground() {
        guard !model.isBusy else { return }
        lastScanAttempt = Date()
        scanWanted = false
        model.scanInBackground()
    }

    private func scanFinished(previous: Report?, report: Report) {
        warnAboutGrowth(from: previous, to: report)
        guard autoCleanupWaitsForScan else { return }
        autoCleanupWaitsForScan = false
        runAutoCleanup()
    }

    /// In a task, so it starts after the model has finished taking a new report: it is still busy until then.
    private func runAutoCleanup() {
        Task {
            guard autoCleanup, await model.runAutoCleanup(while: { self.autoCleanup }) != nil else { return }
            autoCleanupLog = AutoCleanup.loadLog()
            scanInBackground()
        }
    }

    private func warnAboutGrowth(from previous: Report?, to report: Report) {
        guard let previous else { return }
        let growth = report.agentWasteTotalBytes - previous.agentWasteTotalBytes
        if growth >= DiskWatch.wasteGrowthBytes {
            notify(
                title: "Temp folders are growing fast",
                body: "Agent and temp folders grew \(bytes(growth)) since the last scan. \(canFreeText)"
            )
        }
        // A leak in a folder SizeBerg does not read shows only here, like agents moving their output to ~/.cache.
        guard let before = previous.diskOverview, let after = report.diskOverview else { return }
        let outside = after.notScannedBytes - before.notScannedBytes
        if outside >= DiskWatch.wasteGrowthBytes {
            notify(
                title: "Something outside the scan is growing",
                body: "Not scanned grew \(bytes(outside)) since the last scan, in folders SizeBerg does not read. The Disk page shows the trend."
            )
        }
    }

    private func warn(_ event: DiskWatch.Event) {
        switch event {
        case let .lowSpace(free, total):
            notify(title: "Disk almost full", body: "\(bytes(free)) free of \(bytes(total)). \(canFreeText)")
        case let .fastDrop(dropped, minutes):
            notify(title: "Free space is dropping fast", body: "\(bytes(dropped)) gone in the last \(minutes) minutes. \(canFreeText)")
        }
    }

    private var canFreeText: String {
        guard let total = model.report?.reclaimable.totalBytes, total > 0 else { return "Open SizeBerg to see where it went." }
        return "SizeBerg can get back about \(bytes(total))."
    }

    private func notify(title: String, body: String) {
        // A binary run outside an app bundle has no notification center and would crash here.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

extension NSWindow {
    /// The window of the `Settings` scene, by the name SwiftUI gives it. It shows no scan.
    var isSettings: Bool {
        identifier?.rawValue == "com_apple_SwiftUI_Settings_window"
    }
}

extension Notification.Name {
    /// Asks for the main window, from places without a SwiftUI environment such as a clicked notification.
    static let showMainWindow = Notification.Name("SizeBergShowMainWindow")
}

/// The icon in the menu bar. It is always drawn, so it is also what opens the window on request.
struct MenuBarLabel: View {
    let watcher: DiskWatcher
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: IcebergIcon.image(watcher.iconState))
            .accessibilityLabel(watcher.isLow ? "SizeBerg: disk almost full" : "SizeBerg")
            .onReceive(NotificationCenter.default.publisher(for: .showMainWindow)) { _ in
                NSApp.setActivationPolicy(.regular)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
    }
}

/// What opens from the menu bar: free space, what can go, and the few actions there are.
struct MenuBarContent: View {
    let watcher: DiskWatcher
    let model: ScanModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            freeSpace
            if let report = model.report {
                Divider()
                reclaimable(report.reclaimable)
                Divider()
                autoCleanup
                Divider()
                Text(model.isBusy ? "Scanning…" : "Scanned \(report.scannedAt.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Open SizeBerg") { NotificationCenter.default.post(name: .showMainWindow, object: nil) }
                    .keyboardShortcut(.defaultAction)
                    .fixedSize()
                Button("Scan Now") { watcher.scanNow() }
                    .disabled(model.isBusy)
                    .fixedSize()
                Spacer()
                // Icons, so four actions fit the popup without cutting their names short.
                Button("Settings…", systemImage: "gearshape") {
                    // From the menu bar SizeBerg may have no Dock icon; Settings needs the app in front.
                    NSApp.setActivationPolicy(.regular)
                    openSettings()
                    NSApp.activate()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Settings…")
                Button("Quit SizeBerg", systemImage: "power") { NSApp.terminate(nil) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Quit SizeBerg")
            }
        }
        .padding(14)
        // Wide enough for the two named buttons and the two icons at full length.
        .frame(width: 320)
    }

    @ViewBuilder
    private var freeSpace: some View {
        if let volume = watcher.volume {
            // The live reading for the line and the bar alike, not the scan's hours-old one for the bar.
            DiskSpace(volume: volume, overview: model.report?.diskOverview(volume: volume), isLow: watcher.isLow)
        } else {
            Text("Reading free space…")
                .foregroundStyle(.secondary)
        }
    }

    private func reclaimable(_ summary: ReclaimableSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("You can get back about \(bytes(summary.totalBytes))")
                .font(.headline)
                .monospacedDigit()
            line("Stale worktrees", summary.staleBytes)
            line("Agent waste", summary.agentWasteBytes)
            line("Build output and caches", summary.buildOutputBytes)
        }
    }

    private var autoCleanup: some View {
        @Bindable var watcher = watcher
        let recent = AutoCleanup.runs(in: watcher.autoCleanupLog, within: 24 * 60 * 60)
        let freed = recent.reduce(0) { $0 + $1.bytes }
        let names = recent.flatMap(\.items).map(\.name)
        let failures = recent.flatMap(\.failures)
        return VStack(alignment: .leading, spacing: 4) {
            Toggle(AutoCleanupWords.toggle, isOn: $watcher.autoCleanup)
            // The scope is what makes it safe, so it is always in sight, not in a tooltip.
            Text(AutoCleanupWords.scope)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if watcher.autoCleanup || !recent.isEmpty {
                Text(names.isEmpty ? "Nothing deleted in the last 24 hours" : "Freed about \(bytes(freed)) in the last 24 hours")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if !names.isEmpty {
                Text(names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : ""))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
            // Newest first, so the reason shown is the latest one.
            if let latest = failures.first {
                Text("Could not delete \(failures.count == 1 ? latest.name : "\(failures.count) items"): \(latest.reason)")
                    .font(.caption)
                    .foregroundStyle(GroupReport.localWorkColor)
                    .lineLimit(3)
                    .help(failures.map { "\($0.name): \($0.reason)" }.joined(separator: "\n"))
            }
        }
    }

    private func line(_ title: String, _ value: Int64) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(bytes(value))
                .monospacedDigit()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}
