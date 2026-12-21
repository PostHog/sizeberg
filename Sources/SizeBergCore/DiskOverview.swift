import Foundation

/// The whole disk in four sections, the same everywhere SizeBerg shows it: your setup, leftovers of
/// work, what the scan does not read, and free space. Every number comes from the scan or the
/// volume sizes, so nothing beyond the scan is read.
public struct DiskOverview: Sendable, Equatable {
    public enum Section: CaseIterable, Sendable {
        case setup
        case leftovers
        case notScanned
        case free

        public var title: String {
            switch self {
            case .setup: return "Your setup"
            case .leftovers: return "Leftovers"
            case .notScanned: return "Not scanned"
            case .free: return "Free"
            }
        }

        public var detail: String {
            switch self {
            case .setup: return "macOS, apps, your checkouts and folders."
            case .leftovers: return "Worktrees, caches, agent waste and container disks."
            case .notScanned: return "The rest of your disk: ~/Library, media and folders SizeBerg does not read."
            case .free: return "Empty space, as Finder shows it."
            }
        }
    }

    /// What a section is made of. Each item of the scan counts toward one kind.
    public enum Kind: CaseIterable, Sendable {
        case macOS
        case apps
        case checkouts
        case folders
        case worktrees
        case caches
        case agentWaste
        case containers

        public var title: String {
            switch self {
            case .macOS: return "macOS and other volumes"
            case .apps: return "Apps and Homebrew"
            case .checkouts: return "Your checkouts"
            case .folders: return "Your folders"
            case .worktrees: return "Worktrees"
            case .caches: return "Caches"
            case .agentWaste: return "Agent waste"
            case .containers: return "Container disks"
            }
        }

        /// What a fresh setup puts on the disk is setup; what work leaves behind is leftovers.
        public var section: Section {
            switch self {
            case .macOS, .apps, .checkouts, .folders: return .setup
            case .worktrees, .caches, .agentWaste, .containers: return .leftovers
            }
        }

        /// Build output is a view over other items, never a kind of its own.
        public init?(_ group: GroupReport) {
            if group.section != nil {
                self = .agentWaste
                return
            }
            switch group.kind {
            case .mainCheckout: self = .checkouts
            case .project: self = .folders
            case .installed: self = .apps
            case .worktree: self = .worktrees
            case .cache: self = .caches
            case .system: self = .containers
            case .buildOutput: return nil
            }
        }
    }

    public struct Part: Sendable, Equatable, Identifiable {
        public var kind: Kind
        /// Space it really takes, shared data counted once.
        public var bytes: Int64
        /// What deleting every item of this kind that can go returns, together.
        public var getBackBytes: Int64

        public var id: Kind { kind }
    }

    public var totalBytes: Int64
    /// What Finder shows as available, space macOS can purge included.
    public var freeBytes: Int64
    /// Setup and leftover parts, in `Kind` order. Kinds with nothing on the disk are left out.
    public var parts: [Part]
    public var notScannedBytes: Int64

    public func parts(in section: Section) -> [Part] {
        parts.filter { $0.kind.section == section }
    }

    public func bytes(in section: Section) -> Int64 {
        switch section {
        case .setup, .leftovers: return parts(in: section).reduce(0) { $0 + $1.bytes }
        case .notScanned: return notScannedBytes
        case .free: return freeBytes
        }
    }
}

extension Report {
    /// Nil for reports from before the home volume's own size was recorded.
    public var diskOverview: DiskOverview? {
        diskOverview(volume: volume)
    }

    /// The scan's numbers against a newer reading of the volume, as the menu bar takes every few minutes:
    /// space that changed since the scan shows under "not scanned" until the next one.
    public func diskOverview(volume: VolumeInfo) -> DiskOverview? {
        guard let homeUsed = volume.homeVolumeUsedBytes else { return nil }
        // Clones never cross volumes, so a shared set with an item elsewhere is elsewhere entirely.
        let elsewhere = Set(groups.filter { $0.isOnSeparateVolume == true }.map(\.id))
        var bytes: [DiskOverview.Kind: Int64] = [:]
        var deletable: [DiskOverview.Kind: Set<Int>] = [:]
        for group in groups where !elsewhere.contains(group.id) {
            guard let kind = DiskOverview.Kind(group) else { continue }
            // A container disk is one number; walked items count what only they hold.
            bytes[kind, default: 0] += group.kind == .system ? group.apparentBytes : group.freeableAloneBytes
            if group.selectable {
                deletable[kind, default: []].insert(group.id)
            }
        }
        // Shared data stays while any setup item holds a copy, so it counts there first.
        for set in sharedSets where !set.groupIDs.contains(where: elsewhere.contains) {
            let holders = set.groupIDs.filter { $0 != Report.outsideGroupID }.compactMap { group($0) }.compactMap(DiskOverview.Kind.init)
            guard let kind = holders.first(where: { $0.section == .setup }) ?? holders.first else { continue }
            bytes[kind, default: 0] += set.bytes
        }
        let containerUsed = max(0, volume.totalBytes - volume.freeBytes)
        bytes[.macOS] = max(0, containerUsed - homeUsed)
        // Free is what Finder shows: it counts space macOS can purge, like old caches and snapshots, which
        // the home volume reports as used. That space moves from "not scanned" to free, but never more than
        // "not scanned" holds: purgeable space inside scanned folders is counted there already.
        let scannedOnHome = bytes.filter { $0.key != .macOS }.values.reduce(0, +)
        // A newer reading can show less in use than the scan measured, after a delete. The scan's own split
        // then stays until the next scan, so the parts never add up to more than the disk.
        if scannedOnHome > homeUsed, volume != self.volume {
            return diskOverview(volume: self.volume)
        }
        let unscanned = max(0, homeUsed - scannedOnHome)
        let purgeable = min(max(0, volume.availableBytes - volume.freeBytes), unscanned)
        let parts = DiskOverview.Kind.allCases.compactMap { kind -> DiskOverview.Part? in
            guard let used = bytes[kind], used > 0 else { return nil }
            return DiskOverview.Part(kind: kind, bytes: used, getBackBytes: freeableBytes(selection: deletable[kind] ?? []))
        }
        return DiskOverview(
            totalBytes: volume.totalBytes,
            freeBytes: volume.freeBytes + purgeable,
            parts: parts,
            notScannedBytes: unscanned - purgeable
        )
    }
}

/// The four sections after each scan, so a section that grows shows up. One entry per clock hour.
public enum DiskHistory {
    public struct Entry: Codable, Sendable, Equatable {
        public var date: Date
        public var freeBytes: Int64
        public var setupBytes: Int64
        public var leftoverBytes: Int64
        public var notScannedBytes: Int64

        public init(date: Date, overview: DiskOverview) {
            self.date = date
            freeBytes = overview.freeBytes
            setupBytes = overview.bytes(in: .setup)
            leftoverBytes = overview.bytes(in: .leftovers)
            notScannedBytes = overview.notScannedBytes
        }

        public func bytes(in section: DiskOverview.Section) -> Int64 {
            switch section {
            case .setup: return setupBytes
            case .leftovers: return leftoverBytes
            case .notScanned: return notScannedBytes
            case .free: return freeBytes
            }
        }
    }

    public static let keepTime: TimeInterval = 90 * day
    public static let day: TimeInterval = 24 * 60 * 60

    public static var file: URL {
        Report.dataFolder.appendingPathComponent("disk-history.json")
    }

    public static func load(from file: URL = file) -> [Entry] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    /// Adds the report's overview. Rescans come minutes apart while the window is open, so a scan in the
    /// same clock hour as the last entry replaces it: one entry per hour is enough for a trend.
    public static func record(_ report: Report, in file: URL = file) {
        guard let overview = report.diskOverview else { return }
        var entries = load(from: file).filter { report.scannedAt.timeIntervalSince($0.date) < keepTime }
        if let last = entries.last, hour(of: last.date) == hour(of: report.scannedAt) {
            entries.removeLast()
        }
        entries.append(Entry(date: report.scannedAt, overview: overview))
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    private static func hour(of date: Date) -> Int {
        Int(date.timeIntervalSince1970 / 3600)
    }

    /// The newest entry at least `age` older than the last one, or the oldest there is: after a gap
    /// between scans the change still compares two different points.
    public static func baseline(_ entries: [Entry], age: TimeInterval) -> Entry? {
        guard let last = entries.last else { return nil }
        return entries.last { last.date.timeIntervalSince($0.date) >= age } ?? entries.first
    }

    /// The entries within `window` before the last one.
    public static func recent(_ entries: [Entry], within window: TimeInterval) -> [Entry] {
        guard let last = entries.last else { return [] }
        return entries.filter { last.date.timeIntervalSince($0.date) <= window }
    }
}
