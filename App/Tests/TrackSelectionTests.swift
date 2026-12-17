import AppKit
import Foundation
import LibraryKit
import Synchronization
import Testing
import UniformTypeIdentifiers

@MainActor
struct TrackSelectionTests {
    private func makeTrack(id: Int64, path: String? = nil, audioPath: String? = nil, title: String? = nil) throws -> Track {
        let resolvedPath = path ?? "/tmp/song-\(id).flac"
        var payload: [String: Any] = [
            "id": id,
            "rootId": 1,
            "path": resolvedPath,
            "fileSize": 1024,
            "modifiedAt": 1_700_000_000.0,
            "title": title ?? "Song \(id)",
            "artist": "Artist \(id)",
            "album": "Album",
            "isCompilation": false,
            "duration": 180.0,
            "albumKey": "artist\u{1F}album",
            "rating": 0,
            "isLoved": false,
            "playCount": 0,
            "skipCount": 0,
            "dateAdded": 1_700_000_000.0,
        ]
        if let audioPath {
            payload["audioPath"] = audioPath
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(Track.self, from: data)
    }

    @Test func singleClickCommandClickAndShiftClickRanges() {
        let ordered: [Int64] = [10, 20, 30, 40, 50]
        var logic = TrackSelectionLogic()

        logic.handleClick(id: 20, modifiers: .none, orderedIDs: ordered)
        #expect(logic.selectedIDs == [20])
        #expect(logic.anchorID == 20)

        // Shift-click forward selects 20...40 while preserving anchor 20.
        logic.handleClick(id: 40, modifiers: .shift, orderedIDs: ordered)
        #expect(logic.selectedIDs == [20, 30, 40])
        #expect(logic.anchorID == 20)

        // Subsequent Shift-click backward resizes range from preserved anchor 20 -> 10...20.
        logic.handleClick(id: 10, modifiers: .shift, orderedIDs: ordered)
        #expect(logic.selectedIDs == [10, 20])
        #expect(logic.anchorID == 20)

        // Command-click adds 50 and then toggles 10 off.
        logic.handleClick(id: 50, modifiers: .command, orderedIDs: ordered)
        #expect(logic.selectedIDs == [10, 20, 50])
        logic.handleClick(id: 10, modifiers: .command, orderedIDs: ordered)
        #expect(logic.selectedIDs == [20, 50])

        // Command+Shift-click from anchor 50 unions 30...50 into existing selection {20, 50}.
        logic.handleClick(id: 30, modifiers: .commandShift, orderedIDs: ordered)
        #expect(logic.selectedIDs == [20, 30, 40, 50])
    }

    @Test func contextClickPreservesMultiSelectionAndReplacesOutsideSelection() {
        let ordered: [Int64] = [1, 2, 3, 4]
        var logic = TrackSelectionLogic()
        logic.handleClick(id: 1, modifiers: .none, orderedIDs: ordered)
        logic.handleClick(id: 3, modifiers: .command, orderedIDs: ordered)
        #expect(logic.selectedIDs == [1, 3])

        // Right-clicking inside selection keeps both 1 and 3.
        logic.handleContextClick(id: 3)
        #expect(logic.selectedIDs == [1, 3])

        // Right-clicking outside replaces selection with 4.
        logic.handleContextClick(id: 4)
        #expect(logic.selectedIDs == [4])
        #expect(logic.anchorID == 4)
    }

    @Test func selectAllPruneAndOrderedExtraction() throws {
        let tracks = try [1, 2, 3, 4].map { try makeTrack(id: $0) }
        let ordered: [Int64] = [1, 2, 3, 4]
        var logic = TrackSelectionLogic()

        logic.selectAll(orderedIDs: ordered)
        #expect(logic.selectedIDs == [1, 2, 3, 4])

        logic.prune(validIDs: [2, 4])
        #expect(logic.selectedIDs == [2, 4])

        let dragged = logic.orderedSelectedTracks(from: tracks, including: tracks[1])
        #expect(dragged.compactMap(\.id) == [2, 4])

        // Clicking context/drag on an unselected track returns only that track.
        let outside = logic.orderedSelectedTracks(from: tracks, including: tracks[0])
        #expect(outside.compactMap(\.id) == [1])
    }

    @Test func selectedIDsMappingSkipsOutOfRangeRows() throws {
        let tracks = try [1, 2, 3, 4].map { try makeTrack(id: $0) }
        #expect(TrackSelectionLogic.selectedIDs(in: tracks, rowIndexes: [0, 2, 9]) == [1, 3])
        #expect(TrackSelectionLogic.selectedIDs(in: tracks, rowIndexes: []) == [])
        #expect(TrackSelectionLogic.selectedIDs(in: [], rowIndexes: [0]) == [])
    }

    @Test func selectAllRegistrationPrefersItsOwnWindow() {
        typealias Reg = ActiveSongSelectionCoordinator.Registration
        let list = [Reg(id: UUID(), windowNumber: 1, selectAll: { true }),
                    Reg(id: UUID(), windowNumber: nil, selectAll: { true }),
                    Reg(id: UUID(), windowNumber: 2, selectAll: { true })]
        // Exact window wins over a later window-less registration.
        #expect(ActiveSongSelectionCoordinator.preferredRegistration(windowNumber: 1, in: list)?.windowNumber == 1)
        #expect(ActiveSongSelectionCoordinator.preferredRegistration(windowNumber: 2, in: list)?.windowNumber == 2)
        // Unknown window falls back to the window-less registration, then to the last one.
        #expect(ActiveSongSelectionCoordinator.preferredRegistration(windowNumber: 9, in: list)?.windowNumber == nil)
        #expect(ActiveSongSelectionCoordinator.preferredRegistration(windowNumber: nil, in: list)?.windowNumber == nil)
        #expect(ActiveSongSelectionCoordinator.preferredRegistration(windowNumber: 1, in: []) == nil)
    }

    @Test func rebuiltLogicResumesShiftRangeFromAdoptedAnchor() {
        var logic = TrackSelectionLogic(selectedIDs: [20, 50], anchorID: 50)
        logic.handleClick(id: 30, modifiers: .shift, orderedIDs: [10, 20, 30, 40, 50])
        #expect(logic.selectedIDs == [30, 40, 50])
        #expect(logic.anchorID == 50)
    }

    @Test func plainClickIgnoresOrderedIDs() {
        // The gesture layer passes no ordered list for plain clicks (77k rows), so the logic must not need one.
        var logic = TrackSelectionLogic()
        logic.handleClick(id: 30, modifiers: .none, orderedIDs: [])
        #expect(logic.selectedIDs == [30])
        #expect(logic.anchorID == 30)
    }

    @Test func marqueeSweptRangeAndModifiers() {
        #expect(TrackSelectionLogic.sweptRowRange(minY: 10, maxY: 95, rowHeight: 48, count: 10) == (0...1))
        #expect(TrackSelectionLogic.sweptRowRange(minY: 48, maxY: 145, rowHeight: 48, count: 10) == (1...3))
        #expect(TrackSelectionLogic.sweptRowRange(minY: -20, maxY: 5, rowHeight: 48, count: 10) == (0...0))
        #expect(TrackSelectionLogic.sweptRowRange(minY: 500, maxY: 600, rowHeight: 48, count: 5) == nil)

        var logic = TrackSelectionLogic()
        logic.applyMarquee(sweptIDs: [2, 3], baseSelection: [1, 2], modifiers: .none, startAnchor: 2)
        #expect(logic.selectedIDs == [2, 3])

        logic.applyMarquee(sweptIDs: [4, 5], baseSelection: [1, 2], modifiers: .shift, startAnchor: 4)
        #expect(logic.selectedIDs == [1, 2, 4, 5])

        logic.applyMarquee(sweptIDs: [2, 3], baseSelection: [1, 2], modifiers: .command, startAnchor: 2)
        #expect(logic.selectedIDs == [1, 3])
    }

    @Test func dragDecisionCoversFileExportAndMarqueeSweep() {
        // Already-selected row drags files in any direction (including straight down toward the Dock).
        #expect(TrackSelectionLogic.decideDrag(wasRowAlreadySelected: true, isInMarginOrBelowRows: false,
                                             isOnLeadingCoverOrIcon: false, modifiers: .none, dx: 0, dy: 30) == .dragFiles)
        // Grabbing the leading cover/icon drags files in any direction.
        #expect(TrackSelectionLogic.decideDrag(wasRowAlreadySelected: false, isInMarginOrBelowRows: false,
                                             isOnLeadingCoverOrIcon: true, modifiers: .none, dx: 0, dy: 24) == .dragFiles)
        // Horizontal drag on an unselected row drags files immediately (e.g. to Sidebar or Finder).
        #expect(TrackSelectionLogic.decideDrag(wasRowAlreadySelected: false, isInMarginOrBelowRows: false,
                                             isOnLeadingCoverOrIcon: false, modifiers: .none, dx: -24, dy: 8) == .dragFiles)
        // Vertical drag on an unselected row starts rubber-band marquee selection.
        #expect(TrackSelectionLogic.decideDrag(wasRowAlreadySelected: false, isInMarginOrBelowRows: false,
                                             isOnLeadingCoverOrIcon: false, modifiers: .none, dx: 4, dy: 24) == .marqueeSelect)
        // Margin/below-rows or modifier drags always marquee-select.
        #expect(TrackSelectionLogic.decideDrag(wasRowAlreadySelected: false, isInMarginOrBelowRows: true,
                                             isOnLeadingCoverOrIcon: false, modifiers: .none, dx: 20, dy: 0) == .marqueeSelect)
        #expect(TrackSelectionLogic.decideDrag(wasRowAlreadySelected: true, isInMarginOrBelowRows: false,
                                             isOnLeadingCoverOrIcon: false, modifiers: .command, dx: 20, dy: 0) == .marqueeSelect)
    }

    @Test func multiFilePasteboardWritersExportURLsAndInternalPayloadAndCopyMask() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nu-music-drag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file1 = dir.appendingPathComponent("01 Alpha.flac")
        let file2 = dir.appendingPathComponent("02 Beta.mp3")
        let cueFile = dir.appendingPathComponent("Album.flac")
        try Data("a".utf8).write(to: file1)
        try Data("b".utf8).write(to: file2)
        try Data("c".utf8).write(to: cueFile)

        let tracks = try [
            makeTrack(id: 101, path: file1.path),
            makeTrack(id: 102, path: file2.path),
            makeTrack(id: 103, path: "\(cueFile.path)#01", audioPath: cueFile.path),
            makeTrack(id: 104, path: "\(cueFile.path)#02", audioPath: cueFile.path),
        ]

        let writers = TrackDragBuilder.makeWriters(for: tracks)
        #expect(writers.count == 3) // cueFile deduplicated to one physical file URL

        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        let wrote = pb.writeObjects(writers.map(\.writer))
        #expect(wrote)

        let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
        #expect(urls?.map(\.standardizedFileURL.path) == [
            file1.standardizedFileURL.path,
            file2.standardizedFileURL.path,
            cueFile.standardizedFileURL.path,
        ])

        let filenames = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String]
        #expect(filenames?.count == 3)

        let jsonData = try #require(pb.pasteboardItems?.first?.data(forType: NSPasteboard.PasteboardType(UTType.json.identifier)))
        let decoded = try JSONDecoder().decode(TrackTransfer.self, from: jsonData)
        #expect(decoded.ids == [101, 102, 103, 104])

        #expect(TrackDragState.isInternalDragPasteboard(pb))

        let externalPB = NSPasteboard.withUniqueName()
        externalPB.clearContents()
        externalPB.writeObjects([file1 as NSURL])
        #expect(!TrackDragState.isInternalDragPasteboard(externalPB))

        #expect(TrackDraggingSource.operationMask(for: .outsideApplication) == .copy)
        #expect(TrackDraggingSource.operationMask(for: .withinApplication).contains(.copy))
    }

    @Test func flippedDragHostViewAllowsConcurrentOffMainThreadRectConversion() async {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let view = FlippedDragHostView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView?.addSubview(view)

        let rect = NSRect(x: 10, y: 20, width: 236, height: 36)
        let expected = view.convert(rect, to: nil)

        let selector = NSSelectorFromString("convertRect:toView:")
        let imp = view.method(for: selector)
        typealias ConvertRectFn = @convention(c) (AnyObject, Selector, NSRect, AnyObject?) -> NSRect
        let convertFn = unsafeBitCast(imp, to: ConvertRectFn.self)
        nonisolated(unsafe) let unsafeView: AnyObject = view
        let allMatch = Mutex(true)

        let passed = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                DispatchQueue.concurrentPerform(iterations: 256) { _ in
                    let converted = convertFn(unsafeView, selector, rect, nil)
                    if converted != expected {
                        allMatch.withLock { $0 = false }
                    }
                }
                continuation.resume(returning: allMatch.withLock { $0 })
            }
        }
        #expect(passed)
    }
}
