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
            Section {
                diskRow
            }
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

    /// The whole disk, with free space where the other rows show what their items get back.
    private var diskRow: some View {
        Label {
            HStack(spacing: 6) {
                Text(ScanModel.Filter.disk.rawValue)
                Spacer(minLength: 4)
                if let report {
                    Text("\(roundedBytes(report.volume.availableBytes)) free")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: ScanModel.Filter.disk.symbol)
        }
        .tag(ScanModel.Filter.disk)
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
    /// The Disk page shows the same line and bar larger, with the sections listed below instead of a legend.
    var isLarge = false

    var body: some View {
        VStack(alignment: .leading, spacing: isLarge ? 10 : 6) {
            // The overview's free space, so the line and the bar always agree.
            Text("\(bytes(overview?.freeBytes ?? volume.availableBytes)) free of \(bytes(volume.totalBytes))")
                .font(isLarge ? .title2.weight(.semibold) : .headline)
                .monospacedDigit()
                .foregroundStyle(isLow ? GroupReport.localWorkColor : Color.primary)
            if let overview {
                DiskOverviewBar(overview: overview, barHeight: isLarge ? 16 : 8, showsLegend: !isLarge)
            } else {
                ProgressView(value: 1 - volume.availableShare)
                    .accessibilityLabel("Disk used")
            }
        }
    }
}

extension DiskOverview.Section {
    /// The first slots of the validated chart palette, in light and dark, in section order.
    var color: Color {
        switch self {
        case .setup: return .adaptive(light: Color(hex: 0x257DE0), dark: Color(hex: 0x338CED))
        case .leftovers: return .adaptive(light: Color(hex: 0xF47230), dark: Color(hex: 0xE76624))
        case .notScanned: return .adaptive(light: Color(hex: 0x00B894), dark: Color(hex: 0x00A888))
        case .free: return .adaptive(light: Color(hex: 0xF2A600), dark: Color(hex: 0xD28E05))
        }
    }
}

extension DiskOverview {
    /// The sections the bar draws; free is the empty rest.
    var barParts: [SizePart] {
        [Section.setup, .leftovers, .notScanned].map { section in
            SizePart(title: section.title, detail: section.detail, bytes: bytes(in: section), color: section.color)
        }
    }
}

/// A small square in a series color, next to its name.
struct ColorSwatch: View {
    let color: Color
    var size: CGFloat = 8

    var body: some View {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: size, height: size)
    }
}

/// The disk in sections. Every section comes from the scan or the volume sizes, so it costs no extra read.
struct DiskOverviewBar: View {
    let overview: DiskOverview
    var barHeight: CGFloat = 8
    var showsLegend = true

    var body: some View {
        let parts = overview.barParts
        VStack(alignment: .leading, spacing: 6) {
            PartsBar(parts: parts, total: overview.totalBytes)
                .frame(height: barHeight)
            if showsLegend {
                Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 2) {
                    ForEach(parts) { part in
                        GridRow(alignment: .firstTextBaseline) {
                            ColorSwatch(color: part.color)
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
}
