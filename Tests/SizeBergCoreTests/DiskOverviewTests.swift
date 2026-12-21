import Foundation
@testable import SizeBergCore
import Testing

/// The overview splits the whole disk without reading more than the scan. Its parts must add up to
/// what the container uses, and nothing may be counted in two parts.
struct DiskOverviewTests {
    private static let gigabyte: Int64 = 1_000_000_000

    private static func group(_ id: Int, _ kind: GroupKind, bytes: Int64, separateVolume: Bool = false) -> GroupReport {
        var group = GroupReport(id: id, kind: kind, name: "\(kind)", paths: ["/\(id)"], git: nil, buckets: [],
                                apparentBytes: bytes * gigabyte, privateBytes: bytes * gigabyte,
                                freeableAloneBytes: kind == .system ? 0 : bytes * gigabyte,
                                selectable: false, cleanupCommand: nil, note: nil)
        group.isOnSeparateVolume = separateVolume ? true : nil
        return group
    }

    @Test func partsAddUpToTheContainer() throws {
        let volume = VolumeInfo(totalBytes: 1000 * Self.gigabyte, freeBytes: 150 * Self.gigabyte,
                                availableForImportantUsageBytes: nil, homeVolumeUsedBytes: 750 * Self.gigabyte)
        let groups = [
            Self.group(0, .worktree, bytes: 300),
            Self.group(1, .installed, bytes: 40),
            Self.group(2, .system, bytes: 20),
            Self.group(3, .system, bytes: 15, separateVolume: true),
            // A worktree on an external disk, sharing clones with another one there.
            Self.group(4, .worktree, bytes: 200, separateVolume: true),
            Self.group(5, .worktree, bytes: 100, separateVolume: true),
        ]
        let report = Report(scannedAt: Date(), durationSeconds: 1, roots: [], fileCount: 1, errorCount: 0, volume: volume,
                            localSnapshots: [], groups: groups,
                            sharedSets: [SharedSet(groupIDs: [0, Report.outsideGroupID], bytes: 10 * Self.gigabyte, familyCount: 1),
                                         SharedSet(groupIDs: [4, 5], bytes: 50 * Self.gigabyte, familyCount: 1)])

        let overview = try #require(report.diskOverview)

        // The OrbStack disk is on the home volume and counts as scanned; the Nix store and the external
        // worktrees are on volumes of their own.
        #expect(overview.scannedBytes == (300 + 10 + 20) * Self.gigabyte)
        #expect(overview.installedBytes == 40 * Self.gigabyte)
        #expect(overview.notScannedBytes == (750 - 330 - 40) * Self.gigabyte)
        #expect(overview.otherVolumesBytes == (850 - 750) * Self.gigabyte)
        let parts = overview.scannedBytes + overview.installedBytes + overview.notScannedBytes + overview.otherVolumesBytes
        #expect(parts + overview.freeBytes == overview.totalBytes)
    }

    @Test func olderReportsHaveNoOverview() {
        let volume = VolumeInfo(totalBytes: 1000, freeBytes: 100, availableForImportantUsageBytes: nil)
        let report = Report(scannedAt: Date(), durationSeconds: 1, roots: [], fileCount: 0, errorCount: 0, volume: volume,
                            localSnapshots: [], groups: [], sharedSets: [])
        #expect(report.diskOverview == nil)
    }
}
