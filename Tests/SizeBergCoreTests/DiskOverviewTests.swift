import Foundation
@testable import SizeBergCore
import Testing

/// The overview splits the whole disk without reading more than the scan. Its parts must add up to
/// the disk, nothing may count in two parts, and shared data counts on the side that keeps it.
struct DiskOverviewTests {
    private static let gigabyte: Int64 = 1_000_000_000

    private static func group(_ id: Int, _ kind: GroupKind, bytes: Int64, section: AgentWasteSection? = nil,
                              separateVolume: Bool = false, selectable: Bool = false) -> GroupReport {
        var group = GroupReport(id: id, kind: kind, name: "\(kind)", paths: ["/\(id)"], git: nil, buckets: [],
                                apparentBytes: bytes * gigabyte, privateBytes: bytes * gigabyte,
                                freeableAloneBytes: kind == .system ? 0 : bytes * gigabyte,
                                selectable: selectable, cleanupCommand: nil, note: nil, section: section)
        group.isOnSeparateVolume = separateVolume ? true : nil
        return group
    }

    private static func report(_ groups: [GroupReport], sharedSets: [SharedSet] = [], available: Int64? = nil) -> Report {
        let volume = VolumeInfo(totalBytes: 1000 * gigabyte, freeBytes: 150 * gigabyte,
                                availableForImportantUsageBytes: available.map { $0 * gigabyte }, homeVolumeUsedBytes: 750 * gigabyte)
        return Report(scannedAt: Date(), durationSeconds: 1, roots: [], fileCount: 1, errorCount: 0, volume: volume,
                      localSnapshots: [], groups: groups, sharedSets: sharedSets)
    }

    @Test func partsAddUpToTheDisk() throws {
        let groups = [
            Self.group(0, .worktree, bytes: 300, selectable: true),
            Self.group(1, .installed, bytes: 40),
            Self.group(2, .system, bytes: 20),
            Self.group(3, .system, bytes: 15, separateVolume: true),
            Self.group(4, .mainCheckout, bytes: 30),
            Self.group(5, .cache, bytes: 25, section: .scratchpads),
            // Worktrees on an external disk, sharing clones there.
            Self.group(6, .worktree, bytes: 200, separateVolume: true),
            Self.group(7, .worktree, bytes: 100, separateVolume: true),
        ]
        let shared = [
            SharedSet(groupIDs: [0, 4], bytes: 10 * Self.gigabyte, familyCount: 1),
            SharedSet(groupIDs: [0, Report.outsideGroupID], bytes: 5 * Self.gigabyte, familyCount: 1),
            SharedSet(groupIDs: [6, 7], bytes: 50 * Self.gigabyte, familyCount: 1),
        ]
        let overview = try #require(Self.report(groups, sharedSets: shared, available: 160).diskOverview)

        let parts = Dictionary(uniqueKeysWithValues: overview.parts.map { ($0.kind, $0.bytes / Self.gigabyte) })
        // Data a checkout shares with a worktree stays while the checkout stays, so it counts as setup.
        #expect(parts == [.macOS: 100, .apps: 40, .checkouts: 40, .worktrees: 305, .containers: 20, .agentWaste: 25])
        // Deleting the worktree gets back what only it holds; the copy shared with the checkout stays.
        #expect(overview.parts.first { $0.kind == .worktrees }?.getBackBytes == 300 * Self.gigabyte)
        // 10 GB macOS can purge counts as free, as in Finder.
        #expect(overview.freeBytes == 160 * Self.gigabyte)
        #expect(overview.notScannedBytes == (750 - 10 - 430) * Self.gigabyte)
        #expect(DiskOverview.Section.allCases.map { overview.bytes(in: $0) }.reduce(0, +) == overview.totalBytes)
    }

    /// More purgeable space than the unscanned part: the excess sits in scanned folders, already counted.
    @Test func purgeableSpaceNeverPushesThePartsPastTheDisk() throws {
        let overview = try #require(Self.report([Self.group(0, .worktree, bytes: 700)], available: 350).diskOverview)

        #expect(overview.notScannedBytes == 0)
        #expect(overview.freeBytes == 200 * Self.gigabyte)
        #expect(DiskOverview.Section.allCases.map { overview.bytes(in: $0) }.reduce(0, +) == overview.totalBytes)
    }

    /// The menu bar pairs the scan with a newer volume reading. After deleting scanned data, that reading
    /// shows less in use than the scan measured; the scan's split stays, so the parts never pass the disk.
    @Test func aNewerReadingAfterADeleteKeepsTheScanSplit() throws {
        let report = Self.report([Self.group(0, .worktree, bytes: 700)])
        let later = VolumeInfo(totalBytes: 1000 * Self.gigabyte, freeBytes: 250 * Self.gigabyte,
                               availableForImportantUsageBytes: nil, homeVolumeUsedBytes: 650 * Self.gigabyte)

        let overview = try #require(report.diskOverview(volume: later))

        #expect(overview == report.diskOverview)
        #expect(DiskOverview.Section.allCases.map { overview.bytes(in: $0) }.reduce(0, +) == overview.totalBytes)
    }

    @Test func olderReportsHaveNoOverview() {
        let volume = VolumeInfo(totalBytes: 1000, freeBytes: 100, availableForImportantUsageBytes: nil)
        let report = Report(scannedAt: Date(), durationSeconds: 1, roots: [], fileCount: 0, errorCount: 0, volume: volume,
                            localSnapshots: [], groups: [], sharedSets: [])
        #expect(report.diskOverview == nil)
    }

    /// Rescans come minutes apart; the history keeps one entry per hour, the latest one.
    @Test func historyKeepsOneEntryPerHour() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sizeberg-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.down) * 3600)
        for (minutes, worktreeBytes) in [(0, 100), (20, 110), (70, 120), (75, 130)] {
            var report = Self.report([Self.group(0, .worktree, bytes: Int64(worktreeBytes))])
            report.scannedAt = start.addingTimeInterval(Double(minutes) * 60)
            DiskHistory.record(report, in: file)
        }

        let entries = DiskHistory.load(from: file)
        #expect(entries.map { $0.leftoverBytes / Self.gigabyte } == [110, 130])
        #expect(DiskHistory.recent(entries, within: 30 * 60) == [entries[1]])
        // A week back from the last entry there is nothing, so the change starts at the oldest entry.
        #expect(DiskHistory.baseline(entries, age: 7 * DiskHistory.day) == entries[0])
        #expect(DiskHistory.baseline(entries, age: 30 * 60) == entries[0])
    }
}
