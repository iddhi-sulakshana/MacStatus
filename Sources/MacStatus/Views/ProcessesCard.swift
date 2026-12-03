import SwiftUI

struct ProcessesCard: View {
    let topCPU: [ProcessUsage]
    let topMemory: [ProcessUsage]
    let topDownload: [NetworkProcessUsage]
    let topUpload: [NetworkProcessUsage]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(symbol: "list.number", title: "Top Processes", tint: .white.opacity(0.9))
                HStack(alignment: .top, spacing: 16) {
                    column(title: "CPU", tint: Theme.cpu, rows: topCPU) { Fmt.percent($0.cpu) } fraction: { $0.cpu }
                    column(title: "Memory", tint: Theme.memory, rows: topMemory) { Fmt.memory($0.memory) } fraction: { Double($0.memory) }
                }
                Divider().overlay(Color.white.opacity(0.08))
                HStack(alignment: .top, spacing: 16) {
                    column(title: "Download", tint: Theme.download, rows: topDownload, empty: "No traffic") {
                        Fmt.speed($0.download)
                    } fraction: { $0.download }
                    column(title: "Upload", tint: Theme.upload, rows: topUpload, empty: "No traffic") {
                        Fmt.speed($0.upload)
                    } fraction: { $0.upload }
                }
            }
        }
    }

    /// Rows per column, the same as the monitors' `limit`. Every column always takes this many row heights, so the
    /// card (and the popover) doesn't resize when a list grows from, say, 3 to 5 entries.
    private static let slots = 5

    private func column<Row: Identifiable & NamedRow>(title: String, tint: Color, rows: [Row], empty: String = "Sampling…",
                                                      value: @escaping (Row) -> String,
                                                      fraction: @escaping (Row) -> Double) -> some View {
        let peak = rows.map(fraction).max() ?? 1
        return VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(tint)
            ForEach(rows) { row in
                slot(name: row.name, value: value(row), fill: peak > 0 ? fraction(row) / peak : 0, tint: tint)
            }
            ForEach(rows.count..<max(rows.count, Self.slots), id: \.self) { index in
                // Same view as a real row, hidden, so it takes exactly one row's height.
                slot(name: " ", value: " ", fill: 0, tint: tint)
                    .hidden()
                    .overlay(alignment: .topLeading) {
                        if index == 0 {
                            Text(empty).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func slot(name: String, value: String, fill: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(name).font(.system(size: 11)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                Text(value).font(.value(10, weight: .semibold)).foregroundStyle(Theme.secondaryText)
            }
            GeometryReader { geometry in
                Capsule().fill(tint.opacity(0.75)).frame(width: geometry.size.width * CGFloat(fill))
            }
            .frame(height: 2.5)
            .background(Capsule().fill(Color.white.opacity(0.07)))
        }
    }
}

/// Anything with a display name that can be listed in a top-processes column.
protocol NamedRow { var name: String { get } }
extension ProcessUsage: NamedRow {}
extension NetworkProcessUsage: NamedRow {}
