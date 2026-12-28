import SwiftUI
import Photos
import CoreLocation
import MapKit
import LelvoCore

/// Native EXIF Date & Location Editor with Apple Maps place search (Phase 12, Plus).
/// Updates local Photos (`PHAssetChangeRequest`) and the local library cache without re-encoding the image.
struct EditMetadataSheet: View {
    let entry: GalleryEntry

    @ObservedObject private var plus = PlusStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var date: Date
    @State private var includeLocation: Bool
    @State private var placeQuery = ""
    @State private var placeResults: [MKMapItem] = []
    @State private var isSearchingPlaces = false
    @State private var placeSearchEmpty = false
    @State private var selectedPlaceName: String?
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
                        HStack {
                            TextField("Search a city or place", text: $placeQuery)
                                .onSubmit { Task { await searchPlace() } }
                                .onChange(of: placeQuery) { _, _ in placeSearchEmpty = false }
                            if isSearchingPlaces {
                                ProgressView().controlSize(.small)
                            } else if !placeQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                                Button("Search") { Task { await searchPlace() } }
                                    .buttonStyle(.borderless)
                            }
                        }
                        if placeSearchEmpty {
                            Text("No places found. Try a city or landmark name.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !placeResults.isEmpty {
                            ForEach(placeResults.prefix(4), id: \.self) { mapItem in
                                Button {
                                    Haptics.selection()
                                    let coord = mapItem.placemark.coordinate
                                    latitudeText = String(format: "%.6f", coord.latitude)
                                    longitudeText = String(format: "%.6f", coord.longitude)
                                    selectedPlaceName = [mapItem.name, mapItem.placemark.locality, mapItem.placemark.country]
                                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
                                    placeResults = []
                                    placeSearchEmpty = false
                                    errorMessage = nil
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(mapItem.name ?? "Place")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        if let subtitle = [mapItem.placemark.locality, mapItem.placemark.administrativeArea, mapItem.placemark.country]
                                            .compactMap({ $0 }).filter({ !$0.isEmpty }).joined(separator: ", ") as String?, !subtitle.isEmpty {
                                            Text(subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                        if let selectedPlaceName, !selectedPlaceName.isEmpty {
                            LabeledContent("Selected place", value: selectedPlaceName)
                                .font(.caption)
                        }
                        TextField("Latitude", text: $latitudeText)
                            #if os(iOS)
                            .keyboardType(.numbersAndPunctuation)
                            #endif
                            .onChange(of: latitudeText) { _, _ in errorMessage = nil }
                        TextField("Longitude", text: $longitudeText)
                            #if os(iOS)
                            .keyboardType(.numbersAndPunctuation)
                            #endif
                            .onChange(of: longitudeText) { _, _ in errorMessage = nil }
                    }
                } header: {
                    Text("Location")
                } footer: {
                    Text("Updates the photo's date and location in Photos on this \(Device.name) and in your local index.")
                }

                if let err = errorMessage {
                    Section {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(DS.ColorToken.destructive)
                    }
                }
            }
            .platformGroupedForm()
            .navigationTitle("Edit Info")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .interactiveDismissDisabled(isSaving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save") {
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
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 400)
        #endif
    }

    private func searchPlace() async {
        let q = placeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearchingPlaces = true
        placeSearchEmpty = false
        defer { isSearchingPlaces = false }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        if let response = try? await MKLocalSearch(request: req).start() {
            placeResults = response.mapItems
            placeSearchEmpty = response.mapItems.isEmpty
        } else {
            placeResults = []
            placeSearchEmpty = true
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
                errorMessage = "Choose a place or enter a valid latitude (-90 to 90) and longitude (-180 to 180)."
                Haptics.error()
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
            Haptics.success()
            dismiss()
        } catch {
            Haptics.error()
            errorMessage = error.localizedDescription
        }
    }
}
