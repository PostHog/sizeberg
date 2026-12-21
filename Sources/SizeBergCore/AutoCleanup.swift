import Foundation

/// Deletes what needs no person to look at it, once an hour, when turned on.
///
/// Only items whose loss costs a rebuild or a checkout, never work: stale worktrees without local work
/// (every commit on a branch or a remote, nothing uncommitted), and Claude Code scratch folders, temp
/// leftovers and tool caches. Agent waste waits `quietTime` instead of the list's shorter waits, checked
/// again right before each delete. Never main checkouts, folders, package stores, folders in ~/.cache
/// without a cache marker, or anything a process or an agent uses.
public enum AutoCleanup {
    public static let interval: TimeInterval = 60 * 60
    public static let quietTime: TimeInterval = 48 * 60 * 60
    /// Runs older than this leave the log.
    public static let keepTime: TimeInterval = 30 * 24 * 60 * 60

    /// One auto cleanup that deleted something or failed to.
    public struct Run: Codable, Sendable, Equatable {
        public struct Item: Codable, Sendable, Equatable {
            public var name: String
            public var path: String

            public init(name: String, path: String) {
                self.name = name
                self.path = path
            }
        }

        /// An item whose delete went wrong, like a permission error. Items kept on purpose are not failures.
        public struct Failure: Codable, Sendable, Equatable {
            public var name: String
            public var reason: String

            public init(name: String, reason: String) {
                self.name = name
                self.reason = reason
            }
        }

        public var date: Date
        /// Free space after the run minus before it. Auto cleanup may delete only part of an item, so the
        /// report's estimate would overstate it.
        public var bytes: Int64
        public var items: [Item]
        public var failures: [Failure]

        public init(date: Date, bytes: Int64, items: [Item], failures: [Failure] = []) {
            self.date = date
            self.bytes = bytes
            self.items = items
            self.failures = failures
        }
    }

    /// The items auto cleanup may delete in this report.
    public static func selection(in report: Report) -> Set<Int> {
        let ids = report.groups.filter { group in
            guard group.selectable, group.cleanupCommand != nil else { return false }
            switch group.section {
            case .scratchpads, .tempLeftovers, .toolCaches:
                return true
            case .cacheFolders, .other:
                return false
            case nil:
                return group.kind == .worktree && group.git?.status == .stale && group.agent?.isWorking != true
            }
        }
        return Set(ids.map(\.id))
    }

    /// The steps to run, without trims: a trim deletes inside an item that stays, which is for a person to pick.
    public static func steps(in report: Report) -> [CleanupStep] {
        CleanupRunner.plan(for: report, selection: selection(in: report)).steps.filter { !$0.isTrim }
    }

    public static var logFile: URL {
        Report.dataFolder.appendingPathComponent("auto-cleanup.json")
    }

    public static func loadLog(from file: URL = logFile) -> [Run] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Run].self, from: data)) ?? []
    }

    /// Adds a run to the log and drops runs older than `keepTime`.
    public static func record(_ run: Run, in file: URL = logFile, now: Date = Date()) {
        let kept = loadLog(from: file).filter { now.timeIntervalSince($0.date) < keepTime }
        guard let data = try? JSONEncoder().encode(kept + [run]) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Runs within `window` before `now`, newest first.
    public static func runs(in log: [Run], within window: TimeInterval, now: Date = Date()) -> [Run] {
        log.filter { now.timeIntervalSince($0.date) < window }.sorted { $0.date > $1.date }
    }
}
