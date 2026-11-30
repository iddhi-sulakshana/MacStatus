import ChargeLimitKit
import SwiftUI

struct ChargeLimitActions {
    var setLimit: (Int) -> Void = { _ in }
    var install: () -> Void = {}
}

/// Bottom row of the energy card: a slider for the limit, or a button that sets up the helper.
struct ChargeLimitRow: View {
    let state: ChargeLimitState
    let energy: EnergyStats
    let actions: ChargeLimitActions

    @State private var draft = Double(ChargeLimit.off)
    @State private var isDragging = false

    var body: some View {
        switch state {
        case .active(let limit, let paused):
            HStack(spacing: 10) {
                label(value: Int(draft) >= ChargeLimit.off ? "Off" : "\(Int(draft))%")
                Slider(value: $draft,
                       in: Double(ChargeLimit.range.lowerBound)...Double(ChargeLimit.range.upperBound),
                       step: Double(ChargeLimit.step)) { editing in
                    isDragging = editing
                    if !editing, Int(draft) != limit { actions.setLimit(Int(draft)) }
                }
                .controlSize(.small)
                .tint(Theme.charging)
                Text(status(limit: limit, paused: paused))
                    .font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
                    .frame(width: 92, alignment: .trailing)
            }
            .onAppear { draft = Double(limit) }
            .onChange(of: limit) { _, newValue in if !isDragging { draft = Double(newValue) } }

        case .notInstalled, .needsUpdate, .notResponding:
            HStack(spacing: 10) {
                label(value: state == .notInstalled ? "Not set up" : "Helper needs update")
                Spacer()
                Text("Stops charging at a set level").font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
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

    private func label(value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Charge limit").font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
            Text(value).font(.value(12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
        }
        .fixedSize()
    }

    private func status(limit: Int, paused: Bool) -> String {
        if limit >= ChargeLimit.off { return "charges to 100%" }
        if paused { return "holding, not charging" }
        if energy.state == .charging { return "charging to \(limit)%" }
        return "stops at \(limit)%"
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
