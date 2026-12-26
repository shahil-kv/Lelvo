import Testing
@testable import LelvoCore

@Suite struct AlbumFolderTreeTests {
    private let sep = AlbumFolderTree.pathSeparator

    @Test func preservesNestedFoldersAndDuplicateAlbumNamesAcrossFolders() {
        let tree: [AlbumTreeNode] = [
            .folder(id: "f-2016", title: "2016", children: [
                .album(id: "a-2016-trip", title: "Trip", localIds: ["p1"])
            ]),
            .folder(id: "f-2017", title: "2017", children: [
                .album(id: "a-2017-trip", title: "Trip", localIds: ["p2", "p3"]),
                .folder(id: "f-2017-eu", title: "Europe", children: [
                    .album(id: "a-italy", title: "Italy", localIds: ["p4"])
                ])
            ]),
            .album(id: "a-wa", title: "WhatsApp", localIds: ["p5"])
        ]

        let leaves = AlbumFolderTree.allAlbums(in: tree)
        #expect(leaves.map(\.id) == ["a-2016-trip", "a-2017-trip", "a-italy", "a-wa"])
        #expect(leaves.map(\.path) == ["2016\(sep)Trip", "2017\(sep)Trip", "2017\(sep)Europe\(sep)Italy", "WhatsApp"])
        #expect(AlbumFolderTree.albumCount(in: tree) == 4)
        if case .folder(_, _, let children) = tree[1] {
            #expect(AlbumFolderTree.albumCount(in: children) == 2)
        } else {
            Issue.record("Expected 2017 folder")
        }
    }

    @Test func mergesIntoExistingFoldersAndKeepsLegacyFlatMembershipsAccessible() {
        let tree: [AlbumTreeNode] = [
            .folder(id: "f-2017", title: "2017", children: [
                .album(id: "a-chi", title: "chicago", localIds: ["p1"])
            ])
        ]
        // "2017 › chicago" deduplicates against local nested album; legacy flat "chicago " remains accessible.
        let merged = AlbumFolderTree.mergingCloudAlbums(
            ["chicago ", "2017\(sep)chicago", "2017\(sep)NewYork", "Goa", "Berlin"],
            into: tree
        )
        #expect(merged.map(\.title) == ["2017", "Berlin", "chicago", "Goa"])
        if case .folder(_, _, let children) = merged[0] {
            #expect(children.map(\.title) == ["chicago", "NewYork"])
        } else {
            Issue.record("Expected 2017 folder")
        }
    }

    @Test func preservesLiteralSlashesInTopLevelAlbumNames() {
        let top = AlbumFolderTree.encodedPath(folders: [], album: "Work/Trips")
        #expect(top == "Work/Trips")
        #expect(!AlbumFolderTree.isNestedPath(top))
        let split = AlbumFolderTree.splitPath(top)
        #expect(split.folders.isEmpty)
        #expect(split.album == "Work/Trips")

        let merged = AlbumFolderTree.mergingCloudAlbums(["Work/Trips", "2017\(sep)Summer 24/25"], into: [])
        #expect(merged.map(\.title) == ["2017", "Work/Trips"])
        if case .folder(_, _, let children) = merged[0] {
            #expect(children.map(\.title) == ["Summer 24/25"])
        } else {
            Issue.record("Expected 2017 folder")
        }
    }

    @Test func reconstructsCloudOnlyFolderHierarchyAfterFreeUpSpace() {
        let merged = AlbumFolderTree.mergingCloudAlbums(
            ["2016\(sep)Trip", "2017\(sep)Trip", "2017\(sep)Europe\(sep)Italy", "WhatsApp"],
            into: []
        )
        #expect(merged.map(\.title) == ["2016", "2017", "WhatsApp"])
        let leaves = AlbumFolderTree.allAlbums(in: merged)
        #expect(leaves.map(\.path) == ["2016\(sep)Trip", "2017\(sep)Europe\(sep)Italy", "2017\(sep)Trip", "WhatsApp"])
    }

    @Test func prunesEmptyFoldersAndEmptyAlbumsWhenRequested() {
        let tree: [AlbumTreeNode] = [
            .folder(id: "f-empty", title: "2015", children: [
                .album(id: "a-empty", title: "Empty", localIds: [])
            ]),
            .folder(id: "f-2017", title: "2017", children: [
                .album(id: "a-empty2", title: "Zero", localIds: []),
                .album(id: "a-chi", title: "chicago", localIds: ["p1"])
            ])
        ]
        let pruned = AlbumFolderTree.pruning(tree, albumCounts: ["a-chi": 5], keepEmptyAlbums: false)
        #expect(pruned.count == 1)
        if case .folder(let id, let title, let children) = pruned[0] {
            #expect(id == "f-2017")
            #expect(title == "2017")
            #expect(children.map(\.id) == ["a-chi"])
        } else {
            Issue.record("Expected 2017 folder")
        }

        let kept = AlbumFolderTree.pruning(tree, albumCounts: ["a-chi": 5], keepEmptyAlbums: true)
        #expect(kept.count == 2)
    }

    @Test func picksFirstCoverAcrossNestedFolders() {
        let children: [AlbumTreeNode] = [
            .folder(id: "f-sub", title: "Sub", children: [
                .album(id: "a-1", title: "One", localIds: []),
                .album(id: "a-2", title: "Two", localIds: [])
            ])
        ]
        #expect(AlbumFolderTree.firstCover(in: children, coversByAlbumId: ["a-2": "cover-2"]) == "cover-2")
        #expect(AlbumFolderTree.firstCover(in: children, coversByAlbumId: [String: String]()) == nil)
    }
}
