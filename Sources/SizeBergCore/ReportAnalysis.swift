import Foundation

extension Report {
    /// In Application Support, not Caches: cleaners like Mole empty ~/Library/Caches, and the next
    /// scan then reads every folder again.
    public static let dataFolder: URL = {
        let library = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        let folder = library.appendingPathComponent("Application Support/SizeBerg")
        let old = library.appendingPathComponent("Caches/sizeberg")
        if !FileManager.default.fileExists(atPath: folder.path), FileManager.default.fileExists(atPath: old.path) {
            try? FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.moveItem(at: old, to: folder)
        }
        return folder
    }()

    public static var cacheURL: URL {
        dataFolder.appendingPathComponent("last-scan.json")
    }

    public static func loadCached() -> Report? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        return try? decoder.decode(Report.self, from: data)
    }

    /// Removes the last report and the per-folder scan cache, so the next scan starts from nothing.
    /// macOS still holds recently read file metadata in memory, so that scan is faster than one after a restart.
    public static func clearCaches() throws {
        let directory = cacheURL.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    public func saveToCache() throws {
        let url = Report.cacheURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jsonData().write(to: url, options: .atomic)
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func group(_ id: Int) -> GroupReport? {
        if id == Report.buildOutputID {
            return buildOutputItem
        }
        if let section = AgentWasteSection.allCases.first(where: { $0.itemID == id }) {
            return sectionItem(section)
        }
        return groups.indices.contains(id) && groups[id].id == id ? groups[id] : groups.first { $0.id == id }
    }

    /// The scanned groups, plus the build output item when there is build output to delete.
    public var items: [GroupReport] {
        groups + [buildOutputItem].compactMap { $0 }
    }

    /// Build output and caches of every checkout, worktree and folder, as one item to delete.
    /// The items stay; the next build or tool run puts these folders back.
    public var buildOutputItem: GroupReport? {
        let holders = groups.filter { $0.trimBytes > 0 }
        guard !holders.isEmpty else { return nil }
        let bytes = trimAllBytes
        return GroupReport(
            id: Report.buildOutputID, kind: .buildOutput, name: "Build output and caches", paths: [], git: nil, buckets: [],
            apparentBytes: holders.flatMap(\.trimmableBuckets).reduce(0) { $0 + $1.apparentBytes },
            privateBytes: bytes, freeableAloneBytes: bytes, selectable: true, cleanupCommand: nil,
            note: "The next build or tool run puts these folders back. Dependencies stay, and so do folders that hold files git tracks."
        )
    }

    public var walkedGroups: [GroupReport] {
        groups.filter { $0.kind != .system }
    }

    /// The sum `du` would show for every scanned folder.
    public var duTotalBytes: Int64 {
        walkedGroups.reduce(0) { $0 + $1.apparentBytes }
    }

    /// Where the whole disk goes, from the volume sizes and the scan: nothing beyond the scan is read.
    /// Nil for reports from before the home volume's own size was recorded.
    public var diskOverview: DiskOverview? {
        guard let homeUsed = volume.homeVolumeUsedBytes else { return nil }
        // Clones never cross volumes, so a shared set with a group elsewhere is elsewhere entirely.
        let elsewhere = Set(groups.filter { $0.isOnSeparateVolume == true }.map(\.id))
        let onHome = groups.filter { !elsewhere.contains($0.id) }
        let items = onHome.filter { !$0.kind.isSizeOnly }.reduce(0) { $0 + $1.freeableAloneBytes }
        let shared = sharedSets.filter { !$0.groupIDs.contains(where: elsewhere.contains) }.reduce(0) { $0 + $1.bytes }
        let containers = onHome.filter { $0.kind == .system }.reduce(0) { $0 + $1.apparentBytes }
        let installed = onHome.filter { $0.kind == .installed }.reduce(0) { $0 + $1.freeableAloneBytes }
        let scanned = items + shared + containers
        let containerUsed = max(0, volume.totalBytes - volume.freeBytes)
        // Free is what Finder shows: it counts space macOS can purge, like old caches and snapshots, which
        // the home volume reports as used. That space moves from "not scanned" to free.
        let purgeable = max(0, volume.availableBytes - volume.freeBytes)
        return DiskOverview(
            totalBytes: volume.totalBytes,
            freeBytes: volume.availableBytes,
            otherVolumesBytes: max(0, containerUsed - homeUsed),
            installedBytes: installed,
            scannedBytes: scanned,
            notScannedBytes: max(0, homeUsed - purgeable - installed - scanned)
        )
    }

    /// Bytes the scanned folders really occupy, each shared block counted once.
    public var trueTotalBytes: Int64 {
        walkedGroups.reduce(0) { $0 + $1.freeableAloneBytes } + sharedSets.reduce(0) { $0 + $1.bytes }
    }

    /// Shared data that only goes away when every group holding a copy goes.
    public var sharedTogetherBytes: Int64 {
        sharedSets.filter { !$0.groupIDs.contains(Report.outsideGroupID) }.reduce(0) { $0 + $1.bytes }
    }

    /// Shared data with a copy outside the scan (another folder or a local snapshot).
    public var sharedOutsideBytes: Int64 {
        sharedSets.filter { $0.groupIDs.contains(Report.outsideGroupID) }.reduce(0) { $0 + $1.bytes }
    }

    /// What deleting every selected group frees.
    /// The build output item adds only what lies in items the selection keeps: a deleted item frees its build output anyway.
    public func freeableBytes(selection: Set<Int>) -> Int64 {
        let alone = groups.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.freeableAloneBytes }
        let together = sharedSets
            .filter { set in set.groupIDs.allSatisfy { selection.contains($0) } }
            .reduce(0) { $0 + $1.bytes }
        return alone + together + buildOutputBytes(keeping: selection)
    }

    public func apparentBytes(selection: Set<Int>) -> Int64 {
        let trimmed = selection.contains(Report.buildOutputID)
            ? groups.filter { !selection.contains($0.id) }.flatMap(\.trimmableBuckets).reduce(0) { $0 + $1.apparentBytes }
            : 0
        return groups.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.apparentBytes } + trimmed
    }

    private func buildOutputBytes(keeping selection: Set<Int>) -> Int64 {
        guard selection.contains(Report.buildOutputID) else { return 0 }
        return groups.filter { !selection.contains($0.id) }.reduce(0) { $0 + $1.trimBytes }
    }

    /// The items of one agent waste section.
    public func items(in section: AgentWasteSection) -> [GroupReport] {
        groups.filter { $0.section == section }
    }

    /// One row for an agent waste section, with its items' totals. Like a main checkout, it is never deleted itself.
    public func sectionItem(_ section: AgentWasteSection) -> GroupReport? {
        let members = items(in: section)
        guard !members.isEmpty else { return nil }
        return GroupReport(
            id: section.itemID, kind: .cache, name: section.rawValue, paths: [], git: nil, buckets: [],
            apparentBytes: members.reduce(0) { $0 + $1.apparentBytes },
            privateBytes: members.reduce(0) { $0 + $1.privateBytes },
            // Only what can go: items in use and size-only items stay.
            freeableAloneBytes: freeableBytes(selection: Set(members.filter(\.selectable).map(\.id))),
            selectable: false, cleanupCommand: nil, note: section.summary, section: section
        )
    }

    /// Worktrees of the repository whose main checkout is `main`, matched by repository path.
    public func worktrees(of main: GroupReport) -> [GroupReport] {
        guard main.kind == .mainCheckout, let repoPath = main.git?.repoPath else { return [] }
        return groups.filter { $0.kind == .worktree && $0.git?.repoPath == repoPath }
    }

    /// Shared bytes this group holds together with other groups.
    public func sharedWithOthersBytes(_ id: Int) -> Int64 {
        sharedSets.filter { $0.groupIDs.contains(id) }.reduce(0) { $0 + $1.bytes }
    }

    public var packageStoreIDs: Set<Int> {
        Set(groups.filter { $0.kind == .cache && ($0.name.hasPrefix("pnpm store") || $0.name == "uv cache") }.map(\.id))
    }

    /// Stale worktrees without local work, plus the package stores that hold their dependencies.
    public var staleSelection: Set<Int> {
        let stale = groups.filter(\.goesWithStale).map(\.id)
        return Set(stale).union(packageStoreIDs)
    }

    public func label(for set: SharedSet) -> String {
        var names: [String] = []
        var worktrees = 0
        var folders = 0
        var outside = false
        for id in set.groupIDs {
            guard id != Report.outsideGroupID else {
                outside = true
                continue
            }
            guard let group = group(id) else { continue }
            switch group.kind {
            case .worktree, .mainCheckout: worktrees += 1
            case .project: folders += 1
            case .cache, .system, .buildOutput, .installed: names.append(group.name)
            }
        }
        if worktrees == 1, let only = set.groupIDs.compactMap({ group($0) }).first(where: { $0.kind == .worktree || $0.kind == .mainCheckout }) {
            names.append(only.name)
        } else if worktrees > 1 {
            names.append("\(worktrees) checkouts")
        }
        if folders == 1, let only = set.groupIDs.compactMap({ group($0) }).first(where: { $0.kind == .project }) {
            names.append(only.name)
        } else if folders > 1 {
            names.append("\(folders) folders")
        }
        if outside {
            names.append("outside the scan")
        }
        return names.joined(separator: " + ")
    }

    /// Shell commands for the selection, in the order the app runs them.
    public func cleanupPlan(selection: Set<Int>) -> String {
        let steps = CleanupRunner.plan(for: self, selection: selection).steps
        var lines = ["# SizeBerg cleanup plan: gets back about \(ByteFormat.string(freeableBytes(selection: selection)))"]
        let sections: [(String, [GroupKind])] = [
            ("Worktrees (git refuses to remove one with uncommitted changes)", [.worktree]),
            ("Folders: check each one before you delete it", [.project]),
            ("Caches: run these after the worktrees are gone", [.cache]),
        ]
        for (title, kinds) in sections {
            let commands = steps.filter { !$0.isTrim && kinds.contains($0.kind) }.map(\.command)
            guard !commands.isEmpty else { continue }
            lines.append("")
            lines.append("# \(title)")
            lines += commands
        }
        let trims = steps.filter(\.isTrim).map(\.command)
        if !trims.isEmpty {
            lines += ["", "# Build output and caches: leave out folders that hold files git tracks"] + trims
        }
        return lines.joined(separator: "\n")
    }

    /// Items a trim cleans: checkouts, worktrees and folders that hold build output or caches.
    public var trimmableIDs: Set<Int> {
        Set(groups.filter { $0.trimBytes > 0 }.map(\.id))
    }

    /// What trimming every item frees. A lower bound: data shared only among trimmed folders
    /// of several items frees too, and is not counted.
    public var trimAllBytes: Int64 {
        groups.reduce(0) { $0 + $1.trimBytes }
    }

    /// Build output and caches the build output item leaves in place: folders under
    /// `BuildFolder.smallBytes`, and folders git tracks.
    public var buildOutputLeftOut: (smallCount: Int, smallBytes: Int64, trackedCount: Int) {
        let buckets = groups.filter { [.mainCheckout, .worktree, .project].contains($0.kind) && $0.git?.status != .missing }
            .flatMap(\.buckets).filter(\.kind.isTrimmable)
        return (
            buckets.reduce(0) { $0 + ($1.smallFolderCount ?? 0) },
            buckets.reduce(0) { $0 + ($1.smallFolderBytes ?? 0) },
            buckets.reduce(0) { $0 + ($1.trackedFolderCount ?? 0) }
        )
    }
}

/// The disk split into what SizeBerg measures and what it only infers from the volume sizes.
public struct DiskOverview: Sendable, Equatable {
    public var totalBytes: Int64
    public var freeBytes: Int64
    /// macOS, its Preboot, Recovery and VM volumes, and volumes like the Nix store: the container
    /// minus the home volume.
    public var otherVolumesBytes: Int64
    /// Apps and Homebrew.
    public var installedBytes: Int64
    /// Checkouts, caches, agent waste and container disks the scan measures.
    public var scannedBytes: Int64
    /// The rest of the home volume: ~/Library, media, and folders the scan does not walk.
    public var notScannedBytes: Int64
}

extension GitInfo {
    /// Merged into the default branch, or the remote branch is gone: the work landed somewhere.
    public var workIsFinished: Bool {
        mergedIntoDefault == true || upstreamGone
    }

    /// Commits only this worktree holds: on no branch, no remote and not in the default branch.
    /// A report from before 0.1.11 has no branch check, so unpushed commits count there.
    public var hasCommitsOnlyHere: Bool {
        (hasCommitsOnNoBranch ?? hasUnpushedCommits) == true && mergedIntoDefault != true
    }

    /// Uncommitted changes, or commits only this worktree holds. Deleting the worktree would lose them.
    /// Unpushed commits on a branch are not local work: the branch stays in the repository.
    public var hasLocalWork: Bool {
        hasUncommittedChanges == true || hasCommitsOnlyHere
    }
}

extension GroupReport {
    /// Build output and caches in an item that can stay: a checkout, a worktree or a folder.
    public var trimmableBuckets: [BucketReport] {
        guard kind.canTrim, git?.status != .missing else { return [] }
        return buckets.filter { $0.kind.isTrimmable && !($0.folders ?? []).isEmpty }
    }

    public var trimBytes: Int64 {
        trimmableBuckets.reduce(0) { $0 + ($1.foldersFreeBytes ?? $1.freeableAloneBytes) }
    }

    /// What "Select Stale" picks: stale worktrees without local work, and worktrees whose folder is gone.
    public var goesWithStale: Bool {
        (git?.status == .stale || git?.status == .missing) && agent?.isWorking != true
    }

    /// Quiet worktree without local work: safe to propose for deletion.
    public var isStale: Bool {
        git?.status == .stale
    }
}
