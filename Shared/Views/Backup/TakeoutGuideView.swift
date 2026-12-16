import SwiftUI

/// Which import source the guide is for: an external drive/folder, Google Photos, or Google Drive Takeout.
enum TakeoutSource {
    case folder, photos, drive

    var navigationTitle: String {
        switch self {
        case .folder: return "Folder or drive"
        case .photos: return "Google Photos"
        case .drive: return "Google Drive"
        }
    }

    var isTakeout: Bool { self != .folder }

    fileprivate var selectOnly: String { self == .photos ? "Google Photos" : "Drive" }
}

/// How to request a Takeout and bring it here, in three short steps. Choose files stays on screen at the bottom.
struct TakeoutGuideView: View {
    var source: TakeoutSource
    @ObservedObject private var importer = AppEnvironment.shared.importer
    @State private var showsDetails = false
    @State private var destination: Destination?

    /// The import screen, with the files just picked in Files (if any).
    private struct Destination: Hashable {
        var urls: [URL]
        var fresh: Bool
    }

    private struct Step: Identifiable {
        var id: Int
        var title: String
        var text: String
    }

    private var steps: [Step] {
        if source == .folder {
            let step3Text = AppEnvironment.shared.library.isEncrypted
                ? "Each photo and video is encrypted before upload and matched by its fingerprint so nothing uploads twice."
                : "Each photo and video is uploaded as an original file and matched by its fingerprint so nothing uploads twice."
            return [
                Step(id: 1, title: "Connect your drive or folder",
                     text: "Plug in an external drive or SD card, or have a folder of photos and videos ready on this \(Device.name)."),
                Step(id: 2, title: "Pick the folder",
                     text: "Tap **Choose files** and pick one or more folders. Nothing is moved or deleted from your drive."),
                Step(id: 3, title: AppEnvironment.shared.library.isEncrypted ? "Encrypted and matched" : "Uploaded and matched",
                     text: step3Text),
            ]
        }
        return [
            Step(id: 1, title: "Ask Google for a copy",
                 text: "In Google Takeout, tap **Deselect all** and select only **\(source.selectOnly)**. Choose **.zip** and **2 GB**, then create the export."),
            Step(id: 2, title: "Download the zips",
                 text: "Google emails you when it's ready, in a few hours or days. Save the first zip in Files. The links last 7 days."),
            Step(id: 3, title: "Import here",
                 text: "Tap **Choose files** and pick the zip. When it's done, delete it and add the next one."),
        ]
    }

    private var limits: [String] {
        if source == .folder {
            return [
                "Subfolders are included automatically, and non-media files are skipped.",
                "Capture dates come from each photo's EXIF metadata, falling back to the file's modified date when none is present.",
                "Keep the drive connected and Lelvo open until the import finishes. If it stops, plug the drive back in to resume.",
            ]
        }
        return [
            "Photos saved in Google's \"Storage saver\" quality are smaller copies, so they won't match the originals on this \(Device.name) and can appear twice.",
            "For some edited photos Google only exports the edit. Whatever Google gives is imported.",
            "Pixel motion photos import as a still for now.",
            "A Live Photo split across two zips imports as two items.",
        ]
    }

    var body: some View {
        Form {
            Section {
                ForEach(steps) { step in
                    stepRow(step)
                }
                if source.isTakeout {
                    Button {
                        if let url = URL(string: "https://takeout.google.com") { PlatformActions.open(url) }
                    } label: {
                        Label("Open Google Takeout", systemImage: "arrow.up.right.square")
                    }
                }
            } footer: {
                Text("Use Wi-Fi and keep Lelvo open while it imports.")
            }

            Section {
                DisclosureGroup("Good to know", isExpanded: $showsDetails) {
                    ForEach(limits, id: \.self) { limit in
                        Text(limit)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .platformGroupedForm()
        .navigationTitle(source.navigationTitle)
        .safeAreaInset(edge: .bottom) {
            Button(action: mainAction) {
                Text(importer.guideAction.title)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .navigationDestination(item: $destination) { target in
            TakeoutImportView(pending: target.urls, fresh: target.fresh, folderImport: source == .folder)
        }
    }

    /// Choose files opens Files straight away; the import screen opens once something is picked.
    private func mainAction() {
        #if DEBUG
        if TakeoutFixture.enabled {
            destination = Destination(urls: [], fresh: false)
            return
        }
        #endif
        let action = importer.guideAction
        if action == .continueImport {
            destination = Destination(urls: [], fresh: false)
            return
        }
        TakeoutFilePicker.choose { urls in
            guard !urls.isEmpty else { return }
            if case .choose(let fresh) = action {
                destination = Destination(urls: urls, fresh: fresh)
            } else {
                destination = Destination(urls: urls, fresh: false)
            }
        }
    }

    private func stepRow(_ step: Step) -> some View {
        let plain = step.text.replacingOccurrences(of: "*", with: "")
        let styled = (try? AttributedString(markdown: step.text)) ?? AttributedString(plain)
        return HStack(alignment: .top, spacing: 12) {
            Text("\(step.id)")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(.tint))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(step.title).font(.headline)
                Text(styled)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(step.id). \(step.title). \(plain)")
    }
}
