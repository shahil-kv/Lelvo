import Foundation
import Testing
@testable import LelvoCore

@Suite("Wave3Core")
struct Wave3CoreTests {
    @Test func peopleClusteringGroupsSimilarFacesAndRespectsManualMergeAndSplit() {
        let alice1 = DetectedFace(faceId: "f1", photoKey: "p1", embedding: [1, 0, 0, 0])
        let alice2 = DetectedFace(faceId: "f2", photoKey: "p2", embedding: [0.98, 0.15, 0, 0])
        let bob1 = DetectedFace(faceId: "f3", photoKey: "p3", embedding: [0, 1, 0, 0])

        let initial = PeopleClustering.cluster(faces: [alice1, alice2, bob1])
        #expect(initial.count == 2)
        #expect(initial[0].photoKeys == ["p1", "p2"])
        #expect(initial[1].photoKeys == ["p3"])

        // Manual merge + naming persists across re-clustering.
        var overrides = PeopleOverrides()
        overrides.namesByCluster[initial[0].id] = "Alice"
        overrides.merge(
            sourceClusterId: initial[1].id,
            into: initial[0].id,
            targetFaceIds: initial[0].faceIds,
            sourceFaceIds: initial[1].faceIds
        )
        let merged = PeopleClustering.cluster(faces: [alice1, alice2, bob1], overrides: overrides)
        #expect(merged.count == 1)
        #expect(merged[0].name == "Alice")
        #expect(merged[0].photoKeys == ["p1", "p2", "p3"])

        // Manual split ("Not this person") separates f3 cleanly.
        overrides.removeFace("f3", newClusterId: "bob-split")
        overrides.hiddenClusters.insert("bob-split")
        overrides.setCover(clusterId: initial[0].id, faceId: "f2")
        let split = PeopleClustering.cluster(faces: [alice1, alice2, bob1], overrides: overrides)
        #expect(split.count == 2)
        #expect(split.first(where: { $0.id == "bob-split" })?.isHidden == true)
        #expect(split.first(where: { $0.id == initial[0].id })?.coverFaceId == "f2")

        // Merging a named source into an unnamed target preserves the name; zero-norm faces are ignored.
        var nameCarry = PeopleOverrides()
        nameCarry.namesByCluster[initial[1].id] = "Bob"
        nameCarry.merge(
            sourceClusterId: initial[1].id,
            into: initial[0].id,
            targetFaceIds: initial[0].faceIds,
            sourceFaceIds: initial[1].faceIds
        )
        let bad = DetectedFace(faceId: "zero", photoKey: "p0", embedding: [0, 0, 0, 0])
        let carried = PeopleClustering.cluster(faces: [alice1, alice2, bob1, bad], overrides: nameCarry)
        #expect(carried.count == 1)
        #expect(carried[0].name == "Bob")
    }

    @Test func offlinePinPlanAndLibraryInsightsWorkAccurately() {
        let plan = OfflinePinPlan(pinnedAlbumIds: ["Goa"], pinFavorites: true)
        #expect(plan.isPinned(isPlus: true, isFavorite: true, albums: []))
        #expect(plan.isPinned(isPlus: true, isFavorite: false, albums: ["Goa"]))
        #expect(!plan.isPinned(isPlus: true, isFavorite: false, albums: ["Work"]))
        #expect(!plan.isPinned(isPlus: false, isFavorite: true, albums: ["Goa"]))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let d2025 = cal.date(from: DateComponents(year: 2025, month: 6, day: 1))!
        let d2026 = cal.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let report = LibraryInsights.compute(from: [
            .init(createdAt: d2025, bytes: 1_000, isVideo: false, isLivePhoto: false, hasLocation: true),
            .init(createdAt: d2026, bytes: 5_000, isVideo: true, isLivePhoto: false, hasLocation: false),
            .init(createdAt: d2026, bytes: 2_000, isVideo: false, isLivePhoto: true, hasLocation: true),
        ], calendar: cal)
        #expect(report.totalItems == 3)
        #expect(report.totalBytes == 8_000)
        #expect(report.photoCount == 1 && report.videoCount == 1 && report.livePhotoCount == 1)
        #expect(report.geotaggedCount == 2)
        #expect(report.byYear.map(\.year) == [2026, 2025])
        #expect(report.byYear[0].totalBytes == 7_000)
    }
}
