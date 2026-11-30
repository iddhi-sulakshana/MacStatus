import ChargeLimitKit
import SwiftUI

struct ChargeLimitActions {
    var setLimit: (Int) -> Void = { _ in }
    var setHeatLimit: (Int) -> Void = { _ in }
    var install: () -> Void = {}
}

/// Bottom of the energy card: sliders for the charge limit and the heat limit, or a button that sets up the helper.
struct ChargeLimitRow: View {
    let state: ChargeLimitState
    let energy: EnergyStats
    let actions: ChargeLimitActions

    var body: some View {
        switch state {
        case .active(let status):
            VStack(spacing: 8) {
                LimitSlider(title: "Charge limit", value: status.limit,
                            range: ChargeLimit.range, step: ChargeLimit.step, off: ChargeLimit.off,
                            format: { "\($0)%" }, status: levelStatus(status), commit: actions.setLimit)
                LimitSlider(title: "Heat limit", value: status.heatLimit ?? ChargeLimit.heatOff,
                            range: ChargeLimit.heatRange, step: 1, off: ChargeLimit.heatOff,
                            format: { "\($0) °C" }, status: heatStatus(status), commit: actions.setHeatLimit)
            }

        case .notInstalled, .needsUpdate, .notResponding:
            HStack(spacing: 10) {
                label(value: state == .notInstalled ? "Not set up" : "Helper needs update")
                Spacer()
                Text("Stops charging at a set level or heat").font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
                setUpButton(title: state == .notInstalled ? "Set Up…" : "Update…")
            }

        case .failed(let message):
            HStack(spacing: 10) {
                label(value: "Unavailable")
                Spacer()
                Text(message).font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
                    .lineLimit(2).multilineTextAlignment(.trailing)
            }

        case .unknown:
            EmptyView()
        }
    }

    private func levelStatus(_ status: ChargeLimitStatus) -> String {
        if status.pausedForHeat == true { return "paused: too warm" }
        if status.limit >= ChargeLimit.off { return "charges to 100%" }
        if status.chargingPaused { return "holding, not charging" }
        if energy.state == .charging { return "charging to \(status.limit)%" }
        return "stops at \(status.limit)%"
    }

    private func heatStatus(_ status: ChargeLimitStatus) -> String {
        let reading = status.batteryTemperature.map { String(format: "battery %.0f °C", $0) } ?? "battery —"
        if status.pausedForHeat == true {
            let resume = Double(status.heatLimit ?? ChargeLimit.heatOff) - ChargeLimit.heatHysteresis
            return String(format: "cooling, resumes ≤ %.0f °C", resume)
        }
        return reading
    }

    private func label(value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Charge limit").font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
            Text(value).font(.value(12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
        }
        .fixedSize()
    }

    private func setUpButton(title: String) -> some View {
        Button(action: actions.install) {
            Text(title).font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(Theme.charging.opacity(0.16)))
                .overlay(Capsule().strokeBorder(Theme.charging.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.charging)
    }
}

/// "Title / value | slider | status". The top of the range means "off". Sends the value only when the drag ends.
private struct LimitSlider: View {
    let title: String
    let value: Int
    let range: ClosedRange<Int>
    let step: Int
    let off: Int
    let format: (Int) -> String
    let status: String
    let commit: (Int) -> Void

    @State private var draft: Double = 0
    @State private var isDragging = false

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
                Text(Int(draft) >= off ? "Off" : format(Int(draft)))
                    .font(.value(12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            }
            .frame(width: 72, alignment: .leading)
            Slider(value: $draft, in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step)) { editing in
                isDragging = editing
                if !editing, Int(draft) != value { commit(Int(draft)) }
            }
            .controlSize(.small)
            .tint(Theme.charging)
            Text(status)
                .font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
                .lineLimit(1).minimumScaleFactor(0.85)
                .frame(width: 118, alignment: .trailing)
        }
        .onAppear { draft = Double(value) }
        .onChange(of: value) { _, newValue in if !isDragging { draft = Double(newValue) } }
    }
}
