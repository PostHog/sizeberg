import Foundation
@testable import SizeBergCore
import Testing

/// Auto cleanup deletes without anyone looking, so it may only take what costs a rebuild or a
/// checkout, and must wait longer than the list does.
struct AutoCleanupTests {
    private static func item(_ id: Int, _ kind: GroupKind, section: AgentWasteSection? = nil, status: WorktreeStatus? = nil,
                             working: Bool = false, selectable: Bool = true) -> GroupReport {
        var group = GroupReport(id: id, kind: kind, name: "item\(id)", paths: ["/x/\(id)"], git: nil, buckets: [],
                                apparentBytes: 1, privateBytes: 1, freeableAloneBytes: 1, selectable: selectable,
                                cleanupCommand: selectable ? "rm -rf /x/\(id)" : nil, note: nil, section: section)
        if let status {
            group.git = GitInfo(repoPath: "/repo", branch: "b\(id)", headDate: nil, lastActive: nil, upstreamGone: false,
                                mergedIntoDefault: nil, hasUncommittedChanges: false, hasUnpushedCommits: false, status: status)
        }
        if working {
            group.agent = AgentState(lastActive: nil, isWorking: true)
        }
        return group
    }

    @Test func takesOnlyWhatCostsARebuildOrACheckout() {
        let groups = [
            Self.item(0, .worktree, status: .stale),
            Self.item(1, .worktree, status: .staleWithLocalWork),
            Self.item(2, .worktree, status: .active),
            Self.item(3, .worktree, status: .stale, working: true),
            Self.item(4, .cache, section: .scratchpads),
            Self.item(5, .cache, section: .tempLeftovers),
            Self.item(6, .cache, section: .toolCaches),
            Self.item(7, .cache, section: .cacheFolders),
            Self.item(8, .cache, section: .scratchpads, selectable: false),
            Self.item(9, .cache),
            Self.item(10, .project),
            Self.item(11, .mainCheckout, status: .active, selectable: false),
        ]
        let report = Report(scannedAt: Date(), durationSeconds: 1, roots: [], fileCount: 1, errorCount: 0,
                            volume: VolumeInfo(totalBytes: 1, freeBytes: 1, availableForImportantUsageBytes: nil),
                            localSnapshots: [], groups: groups, sharedSets: [])

        #expect(AutoCleanup.selection(in: report) == [0, 4, 5, 6])
    }

    /// The list offers a temp leftover after 6 hours; auto cleanup waits 2 days, checked right before deleting.
    @Test func agentWasteWaitsTwoDays() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("sizeberg-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        let temp = base + "/tmp"
        try FileManager.default.createDirectory(atPath: temp + "/tmpaa11bb22", withIntermediateDirectories: true)
        let folder = realPath(temp) + "/tmpaa11bb22"
        let dayLater = Date().addingTimeInterval(24 * 60 * 60)

        #expect(TempLeftovers(tempRoots: [temp], cacheRoot: base + "/cache", now: dayLater).reasonToSkip([folder]) == nil)
        #expect(TempLeftovers(tempRoots: [temp], cacheRoot: base + "/cache", now: dayLater, minimumQuietTime: AutoCleanup.quietTime)
            .reasonToSkip([folder]) == "tmpaa11bb22 changed since the scan.")
    }

    /// The sheet names files git ignores before a manual delete. Auto cleanup has nobody to show them
    /// to, so a worktree with a `.env` only it holds stays.
    @Test func unattendedCleanupKeepsWorktreesWithIgnoredFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sizeberg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo"), worktree = root.appendingPathComponent("topic")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let git = try #require(Shell.find("git"))
        func run(_ arguments: [String], in directory: URL) throws {
            let result = Shell.run(git, ["-C", directory.path, "-c", "user.name=Test", "-c", "user.email=test@example.com"] + arguments, mergeErrors: true)
            try #require(result.status == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
        }
        try run(["init", "-b", "main"], in: repo)
        try Data(".env\n".utf8).write(to: repo.appendingPathComponent(".gitignore"))
        try run(["add", ".gitignore"], in: repo)
        try run(["commit", "-m", "ignore env"], in: repo)
        try run(["worktree", "add", "-b", "topic", worktree.path], in: repo)
        try Data("TOKEN=only-here\n".utf8).write(to: worktree.appendingPathComponent(".env"))
        let step = CleanupStep(groupIDs: [0], name: "topic", kind: .worktree, path: worktree.path,
                               command: "git worktree remove", expectedBytes: 0, repoPath: repo.path)

        #expect(CleanupRunner.reasonToSkip(step) == nil)
        #expect(CleanupRunner.reasonToSkip(step, unattended: true) == "Holds files git ignores that would be lost, like .env.")
    }

    /// A row of temp leftovers gains a new folder most days. Waiting for every folder to be 2 days old
    /// would keep the row forever, so an unattended run takes the ready folders and keeps the rest.
    /// A person picked the whole row, so a manual run still keeps all of it.
    @Test func unattendedRunTakesReadyFoldersOnly() throws {
        let temp = realPath(NSTemporaryDirectory())
        let old = temp + "/tmpsb\(UUID().uuidString.prefix(8).lowercased())", young = temp + "/tmpsb\(UUID().uuidString.prefix(8).lowercased())"
        defer { [old, young].forEach { try? FileManager.default.removeItem(atPath: $0) } }
        for folder in [old, young] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 86_400)], ofItemAtPath: old)
        let step = CleanupStep(groupIDs: [0], name: "tmp*", kind: .cache, path: old, command: "rm -rf", expectedBytes: 0,
                               folders: [old, young], section: .tempLeftovers)

        #expect(CleanupRunner.run(step) == .skipped("\((young as NSString).lastPathComponent) changed since the scan."))
        #expect(FileManager.default.fileExists(atPath: old))

        let outcome = CleanupRunner.run(step, unattended: true)

        #expect(outcome == .partlyDone("Kept 1 of 2 folders. \((young as NSString).lastPathComponent) changed since the scan."))
        #expect(!FileManager.default.fileExists(atPath: old))
        #expect(FileManager.default.fileExists(atPath: young))
    }

    @Test func logKeepsAMonthAndSumsTheLastDay() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sizeberg-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let now = Date()
        let item = AutoCleanup.Run.Item(name: "old-worktree", path: "/x")
        AutoCleanup.record(.init(date: now.addingTimeInterval(-40 * 86_400), bytes: 5, items: [item]), in: file, now: now)
        AutoCleanup.record(.init(date: now.addingTimeInterval(-2 * 86_400), bytes: 7, items: [item]), in: file, now: now)
        AutoCleanup.record(.init(date: now.addingTimeInterval(-3600), bytes: 11, items: [item]), in: file, now: now)

        let log = AutoCleanup.loadLog(from: file)
        #expect(log.map(\.bytes) == [7, 11])
        #expect(AutoCleanup.runs(in: log, within: 86_400, now: now).map(\.bytes) == [11])
    }
}
