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
        .help(frees > 0 ? "Deleting every item here that can go frees \(bytes(frees))" : "")
        .tag(filter)
    }
}

/// Where the whole disk goes, free space, and what du claims against what is really on disk.
struct DiskSummary: View {
    let report: Report

    var body: some View {
        let total = report.volume.totalBytes
        let used = max(0, total - report.volume.freeBytes)
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if let overview = report.diskOverview {
                    DiskOverviewBar(overview: overview)
                } else {
                    ProgressView(value: Double(used), total: Double(max(total, 1)))
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Disk used")
                }
                Text("\(bytes(report.volume.freeBytes)) free of \(bytes(total))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                GridRow {
                    Text("du says")
                        .foregroundStyle(.secondary)
                    Text(bytes(report.duTotalBytes))
                        .strikethrough(color: .secondary)
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                }
                GridRow {
                    Text("Really on disk")
                        .foregroundStyle(.secondary)
                    Text(bytes(report.trueTotalBytes))
                        .fontWeight(.medium)
                }
                GridRow {
                    Text("Shared clones")
                        .foregroundStyle(.secondary)
                    Text(bytes(report.sharedTogetherBytes))
                }
            }
            .font(.caption)
            .monospacedDigit()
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
