import SwiftUI

/// Refined brand-tinted “PLUS” capsule. Marks Plus features in Collections, Settings, paywall and Locked Folder.
struct PlusBadge: View {
    var body: some View {
        Text("PLUS")
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .tracking(0.8)
            .foregroundStyle(DS.ColorToken.brand)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(DS.ColorToken.brand.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(DS.ColorToken.brand.opacity(0.32), lineWidth: 0.75))
            .accessibilityLabel("Plus")
    }
}

extension View {
    /// Title + PLUS capsule, for navigation bars and section headers.
    func plusTitle(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            PlusBadge()
        }
    }
}
