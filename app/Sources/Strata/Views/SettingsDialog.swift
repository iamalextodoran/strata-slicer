import StrataCore
import SwiftUI

/// ⌘, : what's about Strata itself, not about the print. Everything works at once.
struct SettingsDialog: View {
    let model: AppModel
    var body: some View {
        let p = model.preferences
        DialogFrame(icon: .edit, title: "Strata Slicer settings", width: 500, close: { model.closeDialog() }, confirm: { model.dialog = nil }) {
            VStack(alignment: .leading, spacing: 16) {
                row("Appearance") { Segments(all: [(Preferences.Theme.auto, "Like macOS"), (.light, "Light"), (.dark, "Dark")], picked: p.theme) { model.preferences.theme = $0 } }
                row("Check for updates every day", "Asks GitHub for the newest version.") { StrataSwitch(label: "Check for updates every day", isOn: p.checksUpdates) { model.preferences.checksUpdates = $0 } }
                row("Tips", "Short hints, each shown once.") { StrataButton("Show again") { model.dialog = nil; model.showTipsAgain() } }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Prices").font(.system(size: 13, weight: .medium)).accessibilityAddTraits(.isHeader)
                    Text("For what a print costs.").font(.system(size: 12)).foregroundStyle(Color.muted)
                    PriceFields(prices: model.prices) { model.preferences.prices = $0 }
                }
            }
            .padding(16)
        } footer: {
            Spacer()
            StrataButton("Done", kind: .primary, height: 32) { model.dialog = nil }
        }
    }
    private func row(_ title: String, _ detail: String? = nil, @ViewBuilder _ control: () -> some View) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(Color.muted) }
            }
            Spacer()
            control()
        }
    }
}
