import SwiftUI

/// The top of Settings: who is signed in and which library is open, modeled on Apple Settings' account header.
struct AccountCard: View {
    let name: String
    let storage: String
    let library: String
    let isDrive: Bool

    @ScaledMetric(relativeTo: .title2) private var avatar: CGFloat = 52

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: isDrive ? "externaldrive.fill" : "paperplane.fill")
                .font(.system(size: avatar * 0.40, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: avatar, height: avatar)
                .background((isDrive ? Color.green : Color(red: 0.16, green: 0.63, blue: 0.87)).gradient, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text("\(storage) · \(library)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// The end of Settings: a quiet colophon with the mark and version.
struct SettingsFooter: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 6) {
            LelvoMark().fill(Brand.gradient(for: scheme))
                .frame(width: 40, height: 40 / LelvoMark.aspectRatio)
                .accessibilityHidden(true)
            Text("Lelvo")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text("Version \(Bundle.main.displayVersion) · Free and open source")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }
}
