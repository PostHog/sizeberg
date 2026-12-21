import SizeBergCore
import SwiftUI

/// Filters with counts, and what the disk holds at the bottom.
struct SidebarView: View {
    let report: Report?
    @Environment(ScanModel.self) private var model

    var body: some View {
        // List selection on macOS wants an optional; the model always has a filter.
        let selection = Binding<ScanModel.Filter?>(
            get: { model.filter },
            set: { if let filter = $0 { model.filter = filter } }
        )
        List(selection: selection) {
            Section("Items") {
                row(.all)
                row(.worktrees)
                row(.folders)
                row(.caches)
                row(.agentWaste)
            }
            Section("Cleanup") {
                row(.stale)
                row(.plan)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let report {
                DiskSummary(report: report)
            }
        }
    }

    /// The filter with what deleting its deletable items frees together, and how many items it shows.
    private func row(_ filter: ScanModel.Filter) -> some View {
        let groups = report.map { model.groups(in: $0, filter: filter) } ?? []
        let frees = report?.freeableBytes(selection: Set(groups.filter(\.selectable).map(\.id))) ?? 0
        return Label {
            HStack(spacing: 6) {
                Text(filter.rawValue)
                Spacer(minLength: 4)
                if frees > 0 {
                    Text(roundedBytes(frees))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: filter.symbol)
        }
        .badge(groups.count)
        .help(frees > 0 ? "Deleting every item here that can go gets back \(bytes(frees))" : "")
        .tag(filter)
    }
}

/// Where the whole disk goes and how much is free, in the same words as the menu bar.
struct DiskSummary: View {
    let report: Report

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DiskSpace(volume: report.volume, overview: report.diskOverview)
            Text(scanFacts)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var scanFacts: String {
        var parts = ["\(report.fileCount.formatted()) files in \(Int(report.durationSeconds.rounded())) s"]
        if let reused = report.reusedGroupCount, reused > 0, let walked = report.walkedGroupCount {
            parts.append("\(walked) changed, \(reused) reused")
        }
        if report.errorCount > 0 {
            parts.append("\(report.errorCount.formatted()) unreadable")
        }
        return parts.joined(separator: " · ")
    }
}

/// Free space, then the disk in parts. The sidebar and the menu bar show this same view.
struct DiskSpace: View {
    let volume: VolumeInfo
    /// Nil before the first scan, or for a report from before the overview: then only free space shows.
    let overview: DiskOverview?
    var isLow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(bytes(volume.availableBytes)) free of \(bytes(volume.totalBytes))")
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(isLow ? GroupReport.localWorkColor : Color.primary)
            if let overview {
                DiskOverviewBar(overview: overview)
            } else {
                ProgressView(value: 1 - volume.availableShare)
                    .accessibilityLabel("Disk used")
            }
        }
    }
}

/// The disk in parts: macOS and other volumes, apps, what the scan measures, the rest of the home
/// volume, and free space. Every part comes from the scan or the volume sizes, so it costs no extra read.
struct DiskOverviewBar: View {
    let overview: DiskOverview

    private var parts: [SizePart] {
        [
            SizePart(title: "Scanned", detail: "Checkouts, caches and agent waste SizeBerg measures.", bytes: overview.scannedBytes, color: .accentColor),
            SizePart(title: "Apps", detail: "Applications and Homebrew.", bytes: overview.installedBytes, color: TileBuilder.installedColor),
            SizePart(title: "Not scanned", detail: "The rest of your volume: ~/Library, media and folders the scan does not walk.",
                     bytes: overview.notScannedBytes, color: .orange),
            SizePart(title: "macOS", detail: "macOS and the other volumes it keeps, like VM and Preboot.", bytes: overview.otherVolumesBytes, color: .gray),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PartsBar(parts: parts, total: overview.totalBytes)
                .frame(height: 8)
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 2) {
                ForEach(parts) { part in
                    GridRow(alignment: .firstTextBaseline) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(part.color)
                            .frame(width: 8, height: 8)
                        Text(part.title)
                            .foregroundStyle(.secondary)
                        Text(bytes(part.bytes))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                    }
                    .help(part.detail)
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.caption)
        }
    }
}
