import SizeBergCore
import SwiftUI

/// Splits what du counts for one item into what deleting it alone frees, what it shares with
/// other items, and copies du counts more than once.
struct SizeBreakdown: View {
    let report: Report
    let group: GroupReport

    var body: some View {
        let alone = group.freeableAloneBytes
        let shared = report.sharedWithOthersBytes(group.id)
        let countedAgain = max(0, group.apparentBytes - alone - shared)
        let parts = [
            SizePart(title: "Get back", detail: "Only this item holds it.", bytes: alone, color: .accentColor),
            SizePart(title: "Shared", detail: "Comes back once every copy goes.", bytes: shared, color: TileBuilder.sharedColor),
            SizePart(title: "Counted twice by Finder", detail: "The same data, counted again.", bytes: countedAgain, color: Color.secondary.opacity(0.35)),
        ].filter { $0.bytes > 0 }
        let total = max(parts.reduce(0) { $0 + $1.bytes }, 1)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(bytes(alone))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                Text("to get back")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Finder shows \(bytes(group.apparentBytes))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            PartsBar(parts: parts, total: total)
                .frame(height: 10)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                ForEach(parts) { part in
                    GridRow(alignment: .firstTextBaseline) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(part.color)
                            .frame(width: 10, height: 10)
                        Text(part.title)
                        Text(bytes(part.bytes))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                        Text(part.detail)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.callout)
        }
    }
}

/// One colored part of a size bar.
struct SizePart: Identifiable {
    var title: String
    var detail: String
    var bytes: Int64
    var color: Color

    var id: String { title }
}

/// A bar split into parts by size. Parts that add up to less than `total` leave the rest empty.
struct PartsBar: View {
    let parts: [SizePart]
    let total: Int64

    var body: some View {
        let shown = parts.filter { $0.bytes > 0 }
        GeometryReader { geometry in
            HStack(spacing: 1) {
                ForEach(shown) { part in
                    Rectangle()
                        .fill(part.color)
                        .frame(width: max(2, (geometry.size.width - CGFloat(shown.count - 1)) * CGFloat(part.bytes) / CGFloat(max(total, 1))))
                        .help("\(part.title): \(bytes(part.bytes)). \(part.detail)")
                }
                Spacer(minLength: 0)
            }
            .background(Color.secondary.opacity(0.15))
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityHidden(true)
    }
}
