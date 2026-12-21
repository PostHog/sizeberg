import Charts
import SizeBergCore
import SwiftUI

/// The whole disk: your setup against the leftovers of work, what the scan does not read, and how each
/// section moved lately.
struct DiskPage: View {
    let report: Report
    @Environment(ScanModel.self) private var model
    @State private var history: [DiskHistory.Entry] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let overview = report.diskOverview {
                    DiskSpace(volume: report.volume, overview: overview, isLarge: true)
                    HStack(alignment: .top, spacing: 16) {
                        partList(.setup, overview)
                        partList(.leftovers, overview)
                        notScanned(overview)
                    }
                    DiskHistoryChart(entries: DiskHistory.recent(history, within: DiskHistoryChart.window))
                } else {
                    Text("Scan again to see the whole disk.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .frame(maxWidth: 960, alignment: .leading)
        }
        // Each scan adds an entry; read the file again off the main thread when a new report arrives.
        .task(id: report.scannedAt) {
            history = await Task.detached(priority: .utility) { DiskHistory.load() }.value
        }
    }

    /// Leftovers show what they use and what deleting them gets back, in the table's words; for worktrees
    /// and agent waste the get back column matches the sidebar.
    private func partList(_ section: DiskOverview.Section, _ overview: DiskOverview) -> some View {
        let showsGetBack = section == .leftovers
        return GroupBox {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("")
                    Text("Uses").gridColumnAlignment(.trailing)
                    if showsGetBack {
                        Text("Get back").gridColumnAlignment(.trailing)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ForEach(overview.parts(in: section)) { part in
                    GridRow {
                        partName(part.kind)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(bytes(part.bytes))
                            .monospacedDigit()
                        if showsGetBack {
                            Text(part.getBackBytes > 0 ? bytes(part.getBackBytes) : "–")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(4)
        } label: {
            header(section, overview)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func partName(_ kind: DiskOverview.Kind) -> some View {
        if let filter = kind.filter {
            Button(kind.title) { model.filter = filter }
                .buttonStyle(.link)
                .help("Show these items")
        } else {
            Text(kind.title)
        }
    }

    private func notScanned(_ overview: DiskOverview) -> some View {
        GroupBox {
            Text("~/Library, photos and media, and folders SizeBerg does not read. If this grows fast, something outside the scan is filling the disk.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            header(.notScanned, overview)
        }
        .frame(maxWidth: .infinity)
    }

    private func header(_ section: DiskOverview.Section, _ overview: DiskOverview) -> some View {
        HStack(spacing: 6) {
            ColorSwatch(color: section.color, size: 10)
            Text(section.title).font(.headline)
            Spacer()
            Text(bytes(overview.bytes(in: section))).font(.headline).monospacedDigit()
        }
    }
}

extension DiskOverview.Kind {
    /// Where the items of a kind are listed. macOS and apps have no items to show.
    var filter: ScanModel.Filter? {
        switch self {
        case .checkouts, .worktrees: return .worktrees
        case .folders: return .folders
        case .caches, .containers: return .caches
        case .agentWaste: return .agentWaste
        case .macOS, .apps: return nil
        }
    }
}

/// The four sections over time, one line each, named at their ends, with a crosshair that reads out a point.
struct DiskHistoryChart: View {
    static let window: TimeInterval = 30 * DiskHistory.day
    private static let week: TimeInterval = 7 * DiskHistory.day

    let entries: [DiskHistory.Entry]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last \(Int(Self.window / DiskHistory.day)) days").font(.headline)
            if let first = entries.first, let last = entries.last, entries.count >= 2 {
                changes(from: DiskHistory.baseline(entries, age: Self.week) ?? first, to: last)
                DiskHistoryLines(entries: entries, last: last)
            } else {
                Text("The chart fills in as SizeBerg scans. It keeps one point per hour for \(Int(DiskHistory.keepTime / DiskHistory.day)) days.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// How each section moved in the last week, or since the history starts.
    private func changes(from earlier: DiskHistory.Entry, to latest: DiskHistory.Entry) -> some View {
        let span = latest.date.timeIntervalSince(earlier.date)
        let since = abs(span - Self.week) < DiskHistory.day
            ? "in the last 7 days" : "since \(earlier.date.formatted(date: .abbreviated, time: .omitted))"
        return HStack(spacing: 20) {
            ForEach(DiskOverview.Section.allCases, id: \.self) { section in
                let change = latest.bytes(in: section) - earlier.bytes(in: section)
                HStack(spacing: 6) {
                    ColorSwatch(color: section.color, size: 10)
                    Text(section.title).foregroundStyle(.secondary)
                    Text(change == 0 ? "±0" : (change > 0 ? "+" : "−") + bytes(abs(change)))
                        .monospacedDigit()
                }
            }
            Text(since).foregroundStyle(.tertiary)
        }
        .font(.callout)
    }
}

/// The lines and the crosshair. The pointer only changes `selected` here, so hovering redraws this view alone.
private struct DiskHistoryLines: View {
    let entries: [DiskHistory.Entry]
    let last: DiskHistory.Entry
    @State private var selected: Date?

    var body: some View {
        Chart {
            ForEach(DiskOverview.Section.allCases, id: \.self) { section in
                ForEach(entries, id: \.date) { entry in
                    LineMark(x: .value("Date", entry.date), y: .value("Bytes", entry.bytes(in: section)),
                             series: .value("Section", section.title))
                        .foregroundStyle(section.color)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                // Each line named at its end, so the color is never the only key.
                PointMark(x: .value("Date", last.date), y: .value("Bytes", last.bytes(in: section)))
                    .foregroundStyle(section.color)
                    .symbolSize(30)
                    .annotation(position: .trailing, alignment: .leading, spacing: 6) {
                        Text(section.title).font(.caption).foregroundStyle(.secondary)
                    }
            }
            if let entry = selectedEntry {
                RuleMark(x: .value("Date", entry.date))
                    .foregroundStyle(Color.secondary.opacity(0.4))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        readout(entry)
                    }
            }
        }
        .chartXSelection(value: $selected)
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
                AxisValueLabel {
                    if let bytes = value.as(Int64.self) {
                        Text(bytes == 0 ? "0" : roundedBytes(bytes))
                    }
                }
            }
        }
        .chartPlotStyle { $0.padding(.trailing, 80) }
        .frame(height: 240)
    }

    /// The entry nearest the pointer.
    private var selectedEntry: DiskHistory.Entry? {
        guard let selected else { return nil }
        return entries.min { abs($0.date.timeIntervalSince(selected)) < abs($1.date.timeIntervalSince(selected)) }
    }

    private func readout(_ entry: DiskHistory.Entry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.date.formatted(date: .abbreviated, time: .shortened)).font(.caption.weight(.semibold))
            ForEach(DiskOverview.Section.allCases, id: \.self) { section in
                HStack(spacing: 6) {
                    ColorSwatch(color: section.color)
                    Text(section.title)
                    Spacer(minLength: 12)
                    Text(bytes(entry.bytes(in: section))).monospacedDigit()
                }
                .font(.caption)
            }
        }
        .padding(8)
        .background(.background, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
    }
}
