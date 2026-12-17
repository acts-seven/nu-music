import AppKit
import Foundation
import LibraryKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Drag payload for songs (their ids), or a whole album (its key too, so a device adds the album, not its songs one by one).
struct TrackTransfer: Codable, Transferable, Equatable, Sendable {
    /// Custom pasteboard marker so internal track drags do not show the external "Drop to Import" overlay.
    static let internalPasteboardType = NSPasteboard.PasteboardType("dev.actsseven.numusic.track")

    var ids: [Int64]
    var albumKey: String?

    init(id: Int64) {
        ids = [id]
    }

    init(ids: [Int64], albumKey: String? = nil) {
        self.ids = ids
        self.albumKey = albumKey
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// Modifier combination on a track click or drag.
enum TrackClickModifiers: Equatable, Sendable {
    case none
    case command
    case shift
    case commandShift

    init(_ flags: NSEvent.ModifierFlags) {
        let relevant = flags.intersection(.deviceIndependentFlagsMask)
        switch (relevant.contains(.command), relevant.contains(.shift)) {
        case (true, true): self = .commandShift
        case (true, false): self = .command
        case (false, true): self = .shift
        case (false, false): self = .none
        }
    }
}

/// Whether a pointer drag starts an external/internal file drag or a marquee selection sweep.
enum TrackDragDecision: Equatable, Sendable {
    case dragFiles
    case marqueeSelect
}

/// Pure multi-selection state and hit/drag rules shared by track lists and the Songs table.
struct TrackSelectionLogic: Equatable, Sendable {
    private(set) var selectedIDs: Set<Int64> = []
    private(set) var anchorID: Int64?

    init(selectedIDs: Set<Int64> = [], anchorID: Int64? = nil) {
        self.selectedIDs = selectedIDs
        self.anchorID = anchorID
    }

    /// Track IDs for a set of row indexes (the Songs table bridge works in indexes, the app in IDs).
    static func selectedIDs(in tracks: [Track], rowIndexes: IndexSet) -> Set<Int64> {
        Set(rowIndexes.compactMap { tracks.indices.contains($0) ? tracks[$0].id : nil })
    }

    mutating func clear() {
        selectedIDs = []
        anchorID = nil
    }

    /// Updates selection for a plain, Command, Shift, or Command+Shift click on `id`.
    mutating func handleClick(id: Int64, modifiers: TrackClickModifiers, orderedIDs: [Int64]) {
        switch modifiers {
        case .none:
            selectedIDs = [id]
            anchorID = id
        case .command:
            if selectedIDs.contains(id) {
                selectedIDs.remove(id)
                if anchorID == id {
                    anchorID = orderedIDs.first(where: { selectedIDs.contains($0) })
                }
            } else {
                selectedIDs.insert(id)
                anchorID = id
            }
        case .shift:
            guard let clickedIdx = orderedIDs.firstIndex(of: id) else {
                selectedIDs = [id]
                anchorID = id
                return
            }
            let anchorIdx = anchorIndex(in: orderedIDs)
            let range = min(anchorIdx, clickedIdx)...max(anchorIdx, clickedIdx)
            selectedIDs = Set(orderedIDs[range])
            if anchorID == nil || !orderedIDs.contains(anchorID!) {
                anchorID = orderedIDs[anchorIdx]
            }
        case .commandShift:
            guard let clickedIdx = orderedIDs.firstIndex(of: id) else {
                selectedIDs.insert(id)
                anchorID = id
                return
            }
            let anchorIdx = anchorIndex(in: orderedIDs)
            let range = min(anchorIdx, clickedIdx)...max(anchorIdx, clickedIdx)
            selectedIDs.formUnion(orderedIDs[range])
            if anchorID == nil || !orderedIDs.contains(anchorID!) {
                anchorID = orderedIDs[anchorIdx]
            }
        }
    }

    /// Preserves an existing multi-selection on right-click; otherwise selects only the clicked track.
    mutating func handleContextClick(id: Int64) {
        guard !selectedIDs.contains(id) else { return }
        selectedIDs = [id]
        anchorID = id
    }

    mutating func selectAll(orderedIDs: [Int64]) {
        selectedIDs = Set(orderedIDs)
        if anchorID == nil || !selectedIDs.contains(anchorID!) {
            anchorID = orderedIDs.first
        }
    }

    mutating func prune(validIDs: Set<Int64>) {
        let trimmed = selectedIDs.intersection(validIDs)
        if trimmed != selectedIDs { selectedIDs = trimmed }
        if let anchorID, !validIDs.contains(anchorID) {
            self.anchorID = trimmed.first
        }
    }

    /// Row indices intersected by a vertical marquee span `[minY, maxY]` for fixed-height rows.
    static func sweptRowRange(minY: CGFloat, maxY: CGFloat, rowHeight: CGFloat, count: Int) -> ClosedRange<Int>? {
        guard count > 0, rowHeight > 0 else { return nil }
        let totalHeight = CGFloat(count) * rowHeight
        guard maxY >= 0, minY < totalHeight else { return nil }
        let first = max(0, min(count - 1, Int(floor(max(0, minY) / rowHeight))))
        let last = max(0, min(count - 1, Int(floor(min(totalHeight - 0.001, maxY) / rowHeight))))
        return first <= last ? (first...last) : nil
    }

    mutating func applyMarquee(sweptIDs: Set<Int64>, baseSelection: Set<Int64>, modifiers: TrackClickModifiers, startAnchor: Int64?) {
        switch modifiers {
        case .none:
            selectedIDs = sweptIDs
            if let startAnchor { anchorID = startAnchor }
        case .shift, .commandShift:
            selectedIDs = baseSelection.union(sweptIDs)
        case .command:
            selectedIDs = baseSelection.symmetricDifference(sweptIDs)
        }
    }

    /// Decides whether a drag starting on a track list exports files or sweeps a selection marquee.
    static func decideDrag(wasRowAlreadySelected: Bool,
                           isInMarginOrBelowRows: Bool,
                           isOnLeadingCoverOrIcon: Bool,
                           modifiers: TrackClickModifiers,
                           dx: CGFloat,
                           dy: CGFloat) -> TrackDragDecision {
        if modifiers != .none { return .marqueeSelect }
        if isInMarginOrBelowRows { return .marqueeSelect }
        if wasRowAlreadySelected { return .dragFiles }
        if isOnLeadingCoverOrIcon { return .dragFiles }
        return abs(dx) >= abs(dy) ? .dragFiles : .marqueeSelect
    }

    /// Tracks in `orderedTracks` order matching the selection (or just `clickedTrack` if it is outside the selection).
    func orderedSelectedTracks(from orderedTracks: [Track], including clickedTrack: Track? = nil) -> [Track] {
        if let clickedTrack {
            guard let id = clickedTrack.id, selectedIDs.contains(id) else { return [clickedTrack] }
            guard selectedIDs.count > 1 else { return [clickedTrack] }
        }
        return orderedTracks.filter { track in
            guard let id = track.id else { return false }
            return selectedIDs.contains(id)
        }
    }

    private func anchorIndex(in orderedIDs: [Int64]) -> Int {
        if let anchorID, let index = orderedIDs.firstIndex(of: anchorID) { return index }
        if let firstSelected = orderedIDs.firstIndex(where: { selectedIDs.contains($0) }) { return firstSelected }
        return 0
    }
}

/// Observable selection wrapper that skips redundant notifications when `logic` is unchanged.
@MainActor @Observable
final class TrackSelectionModel {
    private(set) var logic = TrackSelectionLogic()

    var selectedIDs: Set<Int64> { logic.selectedIDs }

    func clear() {
        apply { $0.clear() }
    }

    func handleClick(id: Int64, modifiers: TrackClickModifiers, orderedIDs: [Int64]) {
        apply { $0.handleClick(id: id, modifiers: modifiers, orderedIDs: orderedIDs) }
    }

    func handleContextClick(id: Int64) {
        apply { $0.handleContextClick(id: id) }
    }

    func selectAll(orderedIDs: [Int64]) {
        apply { $0.selectAll(orderedIDs: orderedIDs) }
    }

    func prune(validIDs: Set<Int64>) {
        apply { $0.prune(validIDs: validIDs) }
    }

    func applyMarquee(sweptIDs: Set<Int64>, baseSelection: Set<Int64>, modifiers: TrackClickModifiers, startAnchor: Int64?) {
        apply { $0.applyMarquee(sweptIDs: sweptIDs, baseSelection: baseSelection, modifiers: modifiers, startAnchor: startAnchor) }
    }

    func orderedSelectedTracks(from orderedTracks: [Track], including clickedTrack: Track? = nil) -> [Track] {
        logic.orderedSelectedTracks(from: orderedTracks, including: clickedTrack)
    }

    private func apply(_ mutation: (inout TrackSelectionLogic) -> Void) {
        var next = logic
        mutation(&next)
        if next != logic { logic = next }
    }
}

/// Tracks active internal drags so `ContentView` does not show "Drop to Import" over them.
@MainActor
enum TrackDragState {
    static var isDraggingInternalTracks = false

    static func isInternalDragPasteboard(_ pasteboard: NSPasteboard = NSPasteboard(name: .drag)) -> Bool {
        if isDraggingInternalTracks { return true }
        return pasteboard.types?.contains(TrackTransfer.internalPasteboardType) == true
    }
}

/// Writes both a sandbox-compatible `NSURL` (for Finder, folders, and external apps) and optional `TrackTransfer` JSON
/// (on the first item, so internal playlist/device drop destinations receive every selected track ID at once).
final class TrackPasteboardWriter: NSObject, NSPasteboardWriting {
    let nsurl: NSURL
    let transferJSON: Data?

    init(url: URL, transferJSON: Data? = nil) {
        self.nsurl = url as NSURL
        self.transferJSON = transferJSON
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types = nsurl.writableTypes(for: pasteboard)
        if transferJSON != nil {
            types.append(NSPasteboard.PasteboardType(UTType.json.identifier))
        }
        types.append(TrackTransfer.internalPasteboardType)
        return types
    }

    func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        if type.rawValue == UTType.json.identifier || type == TrackTransfer.internalPasteboardType {
            return []
        }
        return nsurl.writingOptions(forType: type, pasteboard: pasteboard)
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type.rawValue == UTType.json.identifier {
            return transferJSON
        }
        if type == TrackTransfer.internalPasteboardType {
            return Data("1".utf8)
        }
        return nsurl.pasteboardPropertyList(forType: type)
    }
}

/// Builds `NSDraggingItem` stacks and pasteboard writers for one or many tracks.
enum TrackDragBuilder {
    static func makeWriters(for tracks: [Track], albumKey: String? = nil) -> [(track: Track, writer: TrackPasteboardWriter)] {
        guard !tracks.isEmpty else { return [] }
        let allIDs = tracks.compactMap(\.id)
        let transferData = allIDs.isEmpty ? nil : (try? JSONEncoder().encode(TrackTransfer(ids: allIDs, albumKey: albumKey)))

        var seenPaths = Set<String>()
        var result: [(track: Track, writer: TrackPasteboardWriter)] = []
        result.reserveCapacity(tracks.count)
        for track in tracks {
            let url = track.url
            guard seenPaths.insert(url.path).inserted else { continue }
            let json = result.isEmpty ? transferData : nil
            result.append((track, TrackPasteboardWriter(url: url, transferJSON: json)))
        }
        return result
    }

    nonisolated private static let emptyImageComponents: @Sendable () -> [NSDraggingImageComponent] = { [] }

    @MainActor
    static func makeDraggingItems(for tracks: [Track],
                                  anchorPoint: NSPoint,
                                  albumKey: String? = nil,
                                  artworkImage: ((String) -> NSImage?)? = nil) -> [NSDraggingItem] {
        let entries = makeWriters(for: tracks, albumKey: albumKey)
        guard !entries.isEmpty else { return [] }

        let cardSize = NSSize(width: 236, height: 36)
        let baseOrigin = NSPoint(x: anchorPoint.x - 24, y: anchorPoint.y - cardSize.height / 2)
        let baseFrame = NSRect(origin: baseOrigin, size: cardSize)

        var items: [NSDraggingItem] = []
        items.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            let item = NSDraggingItem(pasteboardWriter: entry.writer)
            if index < 3 {
                let offset = CGFloat(index) * 3
                let frame = baseFrame.offsetBy(dx: offset, dy: offset)
                let preview = renderDragCard(for: entry.track,
                                             artwork: entry.track.artworkHash.flatMap { artworkImage?($0) },
                                             size: cardSize)
                item.setDraggingFrame(frame, contents: preview)
            } else {
                // Keep large drags fast while letting AppKit badge the full selection count.
                item.draggingFrame = baseFrame
                item.imageComponentsProvider = emptyImageComponents
            }
            items.append(item)
        }
        return items
    }

    @MainActor
    private static func renderDragCard(for track: Track, artwork: NSImage?, size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            let bgPath = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            NSColor.windowBackgroundColor.withAlphaComponent(0.94).setFill()
            bgPath.fill()
            NSColor.separatorColor.withAlphaComponent(0.7).setStroke()
            bgPath.lineWidth = 1
            bgPath.stroke()

            let artRect = NSRect(x: 5, y: 5, width: 26, height: 26)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: artRect, xRadius: 4, yRadius: 4).addClip()
            if let artwork {
                artwork.draw(in: artRect, from: .zero, operation: .sourceOver, fraction: 1)
            } else {
                NSColor.quaternaryLabelColor.setFill()
                artRect.fill()
                if let symbol = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil) {
                    let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
                    let tinted = symbol.withSymbolConfiguration(config) ?? symbol
                    let symbolRect = NSRect(x: artRect.midX - 6, y: artRect.midY - 6, width: 12, height: 12)
                    tinted.draw(in: symbolRect, from: .zero, operation: .sourceOver, fraction: 0.8)
                }
            }
            NSGraphicsContext.restoreGraphicsState()

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]
            let artistAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]

            let textX: CGFloat = 38
            let textWidth = size.width - textX - 10
            NSString(string: track.title).draw(in: NSRect(x: textX, y: 17, width: textWidth, height: 15), withAttributes: titleAttrs)
            NSString(string: track.displayArtist).draw(in: NSRect(x: textX, y: 4, width: textWidth, height: 13), withAttributes: artistAttrs)
            return true
        }
    }
}

/// Dragging source that copies music files to external apps/folders without ever moving them out of the library.
final class TrackDraggingSource: NSObject, NSDraggingSource {
    static func operationMask(for context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .generic] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        Self.operationMask(for: context)
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        MainActor.assumeIsolated {
            TrackDragState.isDraggingInternalTracks = true
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        MainActor.assumeIsolated {
            TrackDragState.isDraggingInternalTracks = false
        }
    }
}

/// Routes Command+A in the main window to the currently visible song list without blocking text fields or sheets.
@MainActor
final class ActiveSongSelectionCoordinator {
    static let shared = ActiveSongSelectionCoordinator()

    var isNowPlayingVisible: () -> Bool = { false }

    struct Registration {
        var id: UUID
        var windowNumber: Int?
        var selectAll: @MainActor () -> Bool
    }

    private var registrations: [Registration] = []
    private var keyMonitor: Any?

    private init() {}

    func register(id: UUID, windowNumber: Int? = nil, selectAll: @escaping @MainActor () -> Bool) {
        registrations.removeAll { $0.id == id }
        registrations.append(Registration(id: id, windowNumber: windowNumber, selectAll: selectAll))
        installMonitorIfNeeded()
    }

    func unregister(id: UUID) {
        registrations.removeAll { $0.id == id }
    }

    private func installMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event) ?? event
        }
    }

    /// The registration that should answer Cmd+A in a window: its own lists first, then window-less ones, then any.
    static func preferredRegistration(windowNumber: Int?, in registrations: [Registration]) -> Registration? {
        registrations.last { $0.windowNumber != nil && $0.windowNumber == windowNumber }
            ?? registrations.last { $0.windowNumber == nil }
            ?? registrations.last
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a" else {
            return event
        }
        guard let window = event.window,
              window.identifier?.rawValue.hasPrefix("main") == true,
              window.attachedSheet == nil,
              !(window.firstResponder is NSText),
              !isNowPlayingVisible(),
              let active = Self.preferredRegistration(windowNumber: event.window?.windowNumber, in: registrations) else {
            return event
        }
        return active.selectAll() ? nil : event
    }
}

/// Translucent rubber-band box drawn in AppKit during marquee selection without triggering SwiftUI layout passes.
@MainActor
final class MarqueeSelectionView: NSView {
    var accentColor: NSColor = .controlAccentColor {
        didSet { updateColors() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.borderWidth = 1
        isHidden = true
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    func show(in rect: NSRect) {
        frame = NSRect(x: rect.minX, y: rect.minY, width: max(1, rect.width), height: max(1, rect.height))
        isHidden = false
    }

    func hide() {
        isHidden = true
    }

    private func updateColors() {
        layer?.backgroundColor = accentColor.withAlphaComponent(0.14).cgColor
        layer?.borderColor = accentColor.withAlphaComponent(0.65).cgColor
    }
}

/// Top-left-origin `NSView` whose `isFlipped` getter is `nonisolated`.
/// AppKit's `beginDraggingSession(with:event:source:)` converts dragging frames concurrently via `dispatch_apply`
/// when many items are dragged, calling `isFlipped` on `com.apple.root.utility-qos` worker threads; a
/// `@MainActor`-isolated Swift override traps in `_swift_task_checkIsolatedSwift`.
class FlippedDragHostView: NSView {
    nonisolated override var isFlipped: Bool { true }
}


