import SwiftUI
import Photos
import CoreLocation
import LelvoCore

/// Step 12 (Plus): Native EXIF Date & Location Editor.
/// Updates local Photos (`PHAssetChangeRequest`) and the local library cache without re-encoding the image.
struct EditMetadataSheet: View {
    let entry: GalleryEntry

    @ObservedObject private var plus = PlusStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var date: Date
    @State private var includeLocation: Bool
    @State private var latitudeText: String
    @State private var longitudeText: String
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var showPaywall = false

    init(entry: GalleryEntry) {
        self.entry = entry
        _date = State(initialValue: entry.date ?? Date())
        let lat = entry.asset?.location?.coordinate.latitude ?? entry.item?.latitude
        let lon = entry.asset?.location?.coordinate.longitude ?? entry.item?.longitude
        _includeLocation = State(initialValue: lat != nil && lon != nil)
        _latitudeText = State(initialValue: lat.map { String(format: "%.6f", $0) } ?? "")
        _longitudeText = State(initialValue: lon.map { String(format: "%.6f", $0) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Date & time") {
                    DatePicker("Taken", selection: $date, displayedComponents: [.date, .hourAndMinute])
                }

                Section {
                    Toggle("Include location", isOn: $includeLocation)
                    if includeLocation {
                        TextField("Latitude (e.g. 37.3349)", text: $latitudeText)
                            #if os(iOS)
                            .keyboardType(.numbersAndPunctuation)
                            #endif
                        TextField("Longitude (e.g. -122.0090)", text: $longitudeText)
                            #if os(iOS)
                            .keyboardType(.numbersAndPunctuation)
                            #endif
                    }
                } header: {
                    Text("Location")
                } footer: {
                    Text("Updates the photo's date and GPS coordinates in Photos on this device and in your local index.")
                }

                if let err = errorMessage {
                    Section {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Edit Info")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if !plus.isPlus {
                            showPaywall = true
                        } else {
                            Task { await save() }
                        }
                    }
                    .disabled(isSaving)
                }
            }
            .sheet(isPresented: $showPaywall) {
                PlusPaywallView(context: .metadataEditor)
            }
        }
    }

    private func save() async {
        errorMessage = nil
        var newLat: Double? = nil
        var newLon: Double? = nil
        if includeLocation {
            guard let lat = Double(latitudeText.trimmingCharacters(in: .whitespaces)),
                  let lon = Double(longitudeText.trimmingCharacters(in: .whitespaces)),
                  (-90.0...90.0).contains(lat),
                  (-180.0...180.0).contains(lon) else {
                errorMessage = "Enter a valid latitude (-90 to 90) and longitude (-180 to 180)."
                return
            }
            newLat = lat
            newLon = lon
        }

        isSaving = true
        defer { isSaving = false }

        do {
            if let asset = entry.asset {
                let targetDate = date
                let targetLocation = (newLat != nil && newLon != nil)
                    ? CLLocation(latitude: newLat!, longitude: newLon!)
                    : nil
                try await PHPhotoLibrary.shared().performChanges {
                    let req = PHAssetChangeRequest(for: asset)
                    req.creationDate = targetDate
                    req.location = targetLocation
                }
            }
            if let item = entry.item {
                let targetDate = date
                let targetLat = newLat
                let targetLon = newLon
                let itemId = item.id
                let store = AppEnvironment.shared.store
                try await Task.detached(priority: .userInitiated) {
                    _ = try store.update(id: itemId) {
                        $0.creationDate = targetDate
                        $0.latitude = targetLat
                        $0.longitude = targetLon
                    }
                }.value
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
