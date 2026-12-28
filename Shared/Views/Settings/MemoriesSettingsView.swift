import SwiftUI
import LelvoCore

/// Which kinds of memories to make, like Google Photos' Memory types. On This Day / recent / trips stay free;
/// theme stories (pets, beaches…) are Lelvo Plus (#16E).
struct MemoriesSettingsView: View {
    @ObservedObject private var plus = PlusStore.shared
    @AppStorage("memories.onThisDay") private var onThisDay = true
    @AppStorage("memories.recent") private var recent = true
    @AppStorage("memories.trips") private var trips = true
    @AppStorage("memories.themes") private var themes = true
    @State private var showPlusPaywall = false

    static let didChange = Notification.Name("Lelvo.memoriesSettingsChanged")

    /// The kinds whose toggles are on (does not apply the Plus gate — callers do).
    static var enabled: Set<Memories.KindFilter> {
        Set(Memories.KindFilter.allCases.filter {
            UserDefaults.standard.object(forKey: "memories.\($0.rawValue)") as? Bool ?? true
        })
    }

    var body: some View {
        Form {
            Section {
                Toggle("Years ago on this day", isOn: $onThisDay)
                Toggle("Recent highlights", isOn: $recent)
                Toggle("Trips", isOn: $trips)
                if plus.isPlus {
                    Toggle("Themes: pets, beaches, food and more", isOn: $themes)
                } else if PlusStore.offered && PlusReleaseFlags.memoriesThemes {
                    Button {
                        Haptics.selection()
                        showPlusPaywall = true
                    } label: {
                        HStack {
                            Text("Themes: pets, beaches, food and more")
                                .foregroundStyle(.primary)
                            Spacer()
                            PlusBadge()
                        }
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text(plus.isPlus || !(PlusStore.offered && PlusReleaseFlags.memoriesThemes)
                     ? "Memories are made on this \(Device.name) from your photos' dates, places and what's in them. Nothing is sent anywhere."
                     : "On this day, recent highlights and trips stay free. Theme stories need Lelvo Plus.")
            }
        }
        .platformGroupedForm()
        .navigationTitle("Memories")
        .onChange(of: [onThisDay, recent, trips, themes]) { _, _ in NotificationCenter.default.post(name: Self.didChange, object: nil) }
        .onChange(of: plus.isPlus) { _, _ in NotificationCenter.default.post(name: Self.didChange, object: nil) }
        .sheet(isPresented: $showPlusPaywall) { PlusPaywallView(context: .memoriesThemes) }
    }
}
