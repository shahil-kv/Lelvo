import SwiftUI

/// One "Import" row in Tools opens this, instead of a row per source.
struct ImportSourcesView: View {
    var body: some View {
        List {
            Section {
                NavigationLink { TakeoutGuideView(source: .photos) } label: {
                    ToolLabel("Google Photos", "Bring in your photos with Google Takeout", symbol: "photo.stack", tint: DS.ColorToken.attention)
                }
                NavigationLink { TakeoutGuideView(source: .drive) } label: {
                    ToolLabel("Google Drive", "Bring in photos and videos from your Drive", symbol: "folder", tint: DS.ColorToken.brand)
                }
            }
        }
        .navigationTitle("Import photos")
        .inlineNavigationTitle()
    }
}
