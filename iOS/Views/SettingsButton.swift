import SwiftUI

/// The gear at the top right of every tab, like the profile button in Google Photos: Settings opens as a sheet.
private struct SettingsButtonModifier: ViewModifier {
    /// Hidden while selecting photos, so the top bar holds only ••• and close, like Photos.
    var hidden = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                if !hidden {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { AppModel.shared.openSettings() } label: {
                            Image(systemName: "gearshape")
                                .foregroundStyle(.primary)
                        }
                        .accessibilityLabel("Settings")
                    }
                }
            }
    }
}

extension View {
    func settingsButton(hidden: Bool = false) -> some View { modifier(SettingsButtonModifier(hidden: hidden)) }
}
