import AppKit
import LibraryKit
import PlayerCore
import SwiftUI

/// Vertical track list used by album, playlist and artist pages.
///
/// Only the rows in (or near) the visible part of the enclosing scroll view are built: a playlist of tens of thousands
/// of songs would otherwise create a row body for every one of them. Rows are a fixed height, so the rows that are not
/// built are replaced by padding of exactly the same height and the scroll view keeps its full content size.
struct TrackList: View {
    enum Style { case album, playlist }

    var tracks: [Track]
    var style: Style
    /// Show each row's format and resolution (used when an album mixes configurations).
    var showsQuality = false
    var showsFavouriteDate = false
    /// Tighter rows for small surfaces (the Shelf's flipped cover).
    var isCompact = false
    /// Album the list belongs to (album page, flipped Shelf cover): its songs' menus skip "Go to Album".
    var albumKey: String? = nil
    /// Shared selection model (used on Artist/Composer pages so multiple albums share one selection and Command+A).
    var sharedSelection: TrackSelectionModel? = nil
    /// Full page track order when `sharedSelection` spans multiple `TrackList`s.
    var allPageTracks: [Track]? = nil
    /// Disable on secondary album sections when the parent page registers page-wide Command+A.
    var registersSelectAll = true
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @AppStorage(PlayerBarDensity.key) private var density = PlayerBarDensity.automatic
    @State private var localSelection = TrackSelectionModel()
    @State private var window: NSWindow?
    @State private var visibleRange: Range<Int> = 0..<0
    @State private var frameBox = FrameBox()
    @State private var qualityFrames = QualityButtonFrames()

    nonisolated static let coordinateSpaceName = "TrackListSpace"

    private var activeSelection: TrackSelectionModel { sharedSelection ?? localSelection }
    private var pageTracks: [Track] { allPageTracks ?? tracks }

    /// Fixed height of a row (its divider is an overlay), so the unbuilt rows can be reserved as padding.
    private var rowHeight: CGFloat {
        let base: CGFloat = isCompact ? 36 : (style == .album ? 44 : 48)
        switch density {
        case .automatic, .medium: return base
        case .compact: return style == .playlist ? max(30, base - 6) : base
        case .full: return base + 6
        }
    }

    private var viewportHeight: CGFloat { window?.contentView?.bounds.height ?? 900 }

    /// The rows to build. Before the first measurement, the start of the list, so it is never blank.
    private var shownRange: Range<Int> {
        if visibleRange.isEmpty, !tracks.isEmpty { return 0..<min(tracks.count, 40) }
        return visibleRange
    }

    var body: some View {
        let horizontalInset: CGFloat = isCompact ? 0 : 24
        let playTargetWidth = TrackRow.rowLeadingPadding + (style == .album ? TrackRow.playCellWidth : TrackRow.artworkSize)
        VStack(spacing: 0) {
            ForEach(shownRange, id: \.self) { index in
                row(at: index)
            }
        }
        .padding(.top, CGFloat(shownRange.lowerBound) * rowHeight)
        .padding(.bottom, CGFloat(max(0, tracks.count - shownRange.upperBound)) * rowHeight)
        .coordinateSpace(name: Self.coordinateSpaceName)
        .overlay {
            TrackListGestureOverlay(
                tracks: tracks,
                pageTracks: pageTracks,
                rowHeight: rowHeight,
                horizontalInset: horizontalInset,
                playTargetWidth: playTargetWidth,
                showsQuality: showsQuality,
                registersSelectAll: registersSelectAll,
                qualityFrames: qualityFrames,
                selection: activeSelection,
                accentColor: NSColor(theme.brand),
                isNowPlayingVisible: { [weak model] in model?.isShowingNowPlaying == true },
                artworkImage: { [weak model] hash in
                    if let cached = ArtworkLoader.shared.cached(hash: hash, size: .small) { return cached }
                    guard let model else { return nil }
                    return NSImage(contentsOf: model.artwork.url(for: hash, size: .small))
                },
                onPlayFromRow: { index in
                    guard tracks.indices.contains(index) else { return }
                    model.play(tracks, startAt: index)
                },
                onPlayCellToggle: { index in
                    guard tracks.indices.contains(index) else { return }
                    let track = tracks[index]
                    if model.player.current?.id == track.id {
                        model.player.togglePlayPause()
                    } else {
                        model.play(tracks, startAt: index)
                    }
                }
            )
            .padding(.horizontal, -horizontalInset)
        }
        .background(WindowReader(window: $window).frame(width: 0, height: 0))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            frameBox.frame = frame
            updateVisible(frame)
        }
        .onChange(of: tracks.count) { _, _ in updateVisible(frameBox.frame) }
        .onChange(of: rowHeight) { _, _ in updateVisible(frameBox.frame) }
        .onChange(of: tracks) { _, newTracks in
            // Pruning an empty selection is a no-op; skip building the (potentially huge) ID set for it.
            if sharedSelection == nil, !localSelection.selectedIDs.isEmpty {
                localSelection.prune(validIDs: Set(newTracks.compactMap(\.id)))
            }
        }
    }

    private func row(at index: Int) -> some View {
        let track = tracks[index]
        return TrackRow(track: track, index: index, style: style, isSelected: activeSelection.selectedIDs.contains(track.id ?? -1),
                        showsQuality: showsQuality, showsFavouriteDate: showsFavouriteDate, isCompact: isCompact, rowHeight: rowHeight,
                        menuTracks: { selectedTracks(including: track) }, contextAlbumKey: albumKey, qualityFrames: qualityFrames) {
            model.play(tracks, startAt: index)
        }
        .contentShape(.rect)
        .contextMenu { TrackContextMenu(tracks: selectedTracks(including: track), contextAlbumKey: albumKey) }
        .overlay(alignment: .bottom) {
            // Aligned with the title in both styles (padding + number column or cover + spacing).
            if index < tracks.count - 1 {
                Divider().padding(.leading, 56)
            }
        }
    }

    /// Which rows the enclosing scroll view shows, from the list's frame in the window. The window height is an upper
    /// bound for the page's own viewport, so a few extra rows may be built, never too few.
    private func updateVisible(_ frame: CGRect) {
        guard !tracks.isEmpty, rowHeight > 0 else {
            visibleRange = 0..<0
            return
        }
        let overscan = 8
        let top = max(0, -frame.minY)
        let bottom = min(frame.height, viewportHeight - frame.minY)
        let first = max(0, Int((top / rowHeight).rounded(.down)) - overscan)
        let last = min(tracks.count, Int((max(bottom, top) / rowHeight).rounded(.up)) + overscan)
        let range = first..<max(first, last)
        if range != visibleRange { visibleRange = range }
    }

    private func selectedTracks(including track: Track) -> [Track] {
        activeSelection.orderedSelectedTracks(from: pageTracks, including: track)
    }
}

/// The last measured frame, kept off the view's state: scrolling changes it every frame and only the visible range
/// (which changes once per row) should redraw the list.
private final class FrameBox {
    var frame: CGRect = .zero
}

/// Hit-test frames of `AudioQualityButton` badges in `TrackList`'s coordinate space.
@MainActor
final class QualityButtonFrames {
    var frames: [Int64: CGRect] = [:]
}

/// AppKit gesture layer handling single/Command/Shift clicks, marquee sweep selection, auto-scroll, and multi-file drag.
private struct TrackListGestureOverlay: NSViewRepresentable {
    var tracks: [Track]
    var pageTracks: [Track]
    var rowHeight: CGFloat
    var horizontalInset: CGFloat
    var playTargetWidth: CGFloat
    var showsQuality: Bool
    var registersSelectAll: Bool
    var qualityFrames: QualityButtonFrames
    var selection: TrackSelectionModel
    var accentColor: NSColor
    var isNowPlayingVisible: () -> Bool
    var artworkImage: (String) -> NSImage?
    var onPlayFromRow: (Int) -> Void
    var onPlayCellToggle: (Int) -> Void

    func makeNSView(context: Context) -> TrackListGestureView {
        let view = TrackListGestureView()
        sync(view)
        return view
    }

    func updateNSView(_ view: TrackListGestureView, context: Context) {
        sync(view)
    }

    static func dismantleNSView(_ view: TrackListGestureView, coordinator: ()) {
        view.unregisterSelectAll()
        view.stopAutoScroll()
    }

    private func sync(_ view: TrackListGestureView) {
        view.tracks = tracks
        view.pageTracks = pageTracks
        view.rowHeight = rowHeight
        view.horizontalInset = horizontalInset
        view.playTargetWidth = playTargetWidth
        view.showsQuality = showsQuality
        view.registersSelectAll = registersSelectAll
        view.qualityFrames = qualityFrames
        view.selection = selection
        view.accentColor = accentColor
        view.isNowPlayingVisible = isNowPlayingVisible
        view.artworkImage = artworkImage
        view.onPlayFromRow = onPlayFromRow
        view.onPlayCellToggle = onPlayCellToggle
    }
}

@MainActor
private final class TrackListGestureView: FlippedDragHostView, NSUserInterfaceValidations {
    var tracks: [Track] = []
    var pageTracks: [Track] = []
    var rowHeight: CGFloat = 48
    var horizontalInset: CGFloat = 24
    var playTargetWidth: CGFloat = 44
    var showsQuality = false
    var registersSelectAll = true
    var qualityFrames: QualityButtonFrames?
    var selection: TrackSelectionModel?
    var accentColor: NSColor = .controlAccentColor {
        didSet { marqueeView.accentColor = accentColor }
    }
    var isNowPlayingVisible: () -> Bool = { false }
    var artworkImage: ((String) -> NSImage?)?
    var onPlayFromRow: ((Int) -> Void)?
    var onPlayCellToggle: ((Int) -> Void)?

    private enum DragMode {
        case idle, undecided, marqueeSelecting, draggingFiles
    }

    private let selectAllToken = UUID()
    private let draggingSource = TrackDraggingSource()
    private let marqueeView = MarqueeSelectionView()
    private var mode: DragMode = .idle
    private var downEvent: NSEvent?
    private var downLocal: NSPoint = .zero
    private var lastDragWindowPoint: NSPoint = .zero
    private var modifiers: TrackClickModifiers = .none
    private var downRow: Int?
    private var downTrackID: Int64?
    private var wasRowSelected = false
    private var isOnLeadingPlayCell = false
    private var isInMarginOrBelowRows = false
    private var baseSelection: Set<Int64> = []
    private var autoScrollTimer: Timer?

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(marqueeView)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, registersSelectAll {
            ActiveSongSelectionCoordinator.shared.isNowPlayingVisible = isNowPlayingVisible
            ActiveSongSelectionCoordinator.shared.register(id: selectAllToken, windowNumber: window?.windowNumber) { [weak self] in
                self?.performSelectAll() ?? false
            }
        } else {
            unregisterSelectAll()
            stopAutoScroll()
        }
    }

    func unregisterSelectAll() {
        ActiveSongSelectionCoordinator.shared.unregister(id: selectAllToken)
    }

    func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
    }

    private func performSelectAll() -> Bool {
        let orderedIDs = pageTracks.compactMap(\.id)
        guard !orderedIDs.isEmpty, let selection else { return false }
        selection.selectAll(orderedIDs: orderedIDs)
        return true
    }

    @objc override func selectAll(_ sender: Any?) {
        _ = performSelectAll()
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSResponder.selectAll(_:)) {
            return !pageTracks.isEmpty
        }
        // Decline everything else so the responder chain decides: returning true here would enable
        // unrelated items (Cut, Paste) whenever a row click made this view the first responder.
        return false
    }

    private func rowWidth() -> CGFloat {
        max(0, bounds.width - 2 * horizontalInset)
    }

    private func rowIndex(at local: NSPoint) -> Int? {
        let width = rowWidth()
        let rowX = local.x - horizontalInset
        let totalHeight = CGFloat(tracks.count) * rowHeight
        guard rowHeight > 0, rowX >= 0, rowX <= width, local.y >= 0, local.y < totalHeight else { return nil }
        return min(tracks.count - 1, max(0, Int(floor(local.y / rowHeight))))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        let rowX = local.x - horizontalInset
        let width = rowWidth()
        let rowIdx = rowIndex(at: local)

        if let event = NSApp.currentEvent {
            if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
                if let row = rowIdx, tracks.indices.contains(row), let id = tracks[row].id {
                    selection?.handleContextClick(id: id)
                }
                return nil
            }
            switch event.type {
            case .scrollWheel, .mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate:
                return nil
            default:
                break
            }
        }

        if let row = rowIdx, tracks.indices.contains(row) {
            if rowX >= width - 36 { return nil }
            if showsQuality, let id = tracks[row].id, let frame = qualityFrames?.frames[id],
               frame.insetBy(dx: -2, dy: -2).contains(CGPoint(x: rowX, y: local.y)) {
                return nil
            }
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        stopAutoScroll()
        marqueeView.hide()
        window?.makeFirstResponder(self)

        let local = convert(event.locationInWindow, from: nil)
        let rowX = local.x - horizontalInset
        let rowIdx = rowIndex(at: local)
        let trackID = rowIdx.flatMap { tracks[$0].id }

        downEvent = event
        downLocal = local
        lastDragWindowPoint = event.locationInWindow
        modifiers = TrackClickModifiers(event.modifierFlags)
        downRow = rowIdx
        downTrackID = trackID
        wasRowSelected = trackID.map { selection?.selectedIDs.contains($0) ?? false } ?? false
        isOnLeadingPlayCell = rowIdx != nil && rowX >= 0 && rowX < playTargetWidth
        isInMarginOrBelowRows = rowIdx == nil
        baseSelection = selection?.selectedIDs ?? []
        mode = .undecided
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode != .idle, mode != .draggingFiles else { return }
        let currentLocal = convert(event.locationInWindow, from: nil)
        lastDragWindowPoint = event.locationInWindow
        let dx = currentLocal.x - downLocal.x
        let dy = currentLocal.y - downLocal.y

        if mode == .undecided {
            guard hypot(dx, dy) >= 4 else { return }
            let decision = TrackSelectionLogic.decideDrag(
                wasRowAlreadySelected: wasRowSelected,
                isInMarginOrBelowRows: isInMarginOrBelowRows,
                isOnLeadingCoverOrIcon: isOnLeadingPlayCell,
                modifiers: modifiers,
                dx: dx,
                dy: dy
            )
            if decision == .dragFiles, let row = resolveDownRow(), tracks.indices.contains(row) {
                mode = .draggingFiles
                let track = tracks[row]
                if !wasRowSelected, let id = track.id, let selection {
                    selection.handleClick(id: id, modifiers: .none, orderedIDs: []) // a plain click never reads the order
                }
                let dragged = selection?.orderedSelectedTracks(from: pageTracks, including: track) ?? [track]
                let items = TrackDragBuilder.makeDraggingItems(for: dragged, anchorPoint: downLocal, artworkImage: artworkImage)
                if !items.isEmpty, let downEvent {
                    beginDraggingSession(with: items, event: downEvent, source: draggingSource)
                }
                return
            } else {
                mode = .marqueeSelecting
                startAutoScrollTimer()
            }
        }

        if mode == .marqueeSelecting {
            updateMarquee(to: currentLocal)
        }
    }

    override func mouseUp(with event: NSEvent) {
        stopAutoScroll()
        marqueeView.hide()
        defer {
            mode = .idle
            downEvent = nil
        }
        guard mode == .undecided, let selection else { return }

        if let row = resolveDownRow(), tracks.indices.contains(row) {
            let orderedIDs = modifiers == .none ? [] : pageTracks.compactMap(\.id) // plain clicks never read the order
            if isOnLeadingPlayCell && modifiers == .none && event.clickCount == 1 {
                onPlayCellToggle?(row)
            } else if event.clickCount >= 2 && modifiers == .none {
                if let id = tracks[row].id {
                    selection.handleClick(id: id, modifiers: .none, orderedIDs: orderedIDs)
                }
                onPlayFromRow?(row)
            } else if let id = tracks[row].id {
                selection.handleClick(id: id, modifiers: modifiers, orderedIDs: orderedIDs)
            }
        } else if modifiers == .none {
            selection.clear()
        }
    }

    private func resolveDownRow() -> Int? {
        if let downTrackID, let found = tracks.firstIndex(where: { $0.id == downTrackID }) {
            return found
        }
        if let downRow, tracks.indices.contains(downRow) {
            return downRow
        }
        return nil
    }

    private func updateMarquee(to currentLocal: NSPoint) {
        let minX = max(0, min(bounds.width, min(downLocal.x, currentLocal.x)))
        let maxX = max(0, min(bounds.width, max(downLocal.x, currentLocal.x)))
        let minY = max(0, min(bounds.height, min(downLocal.y, currentLocal.y)))
        let maxY = max(0, min(bounds.height, max(downLocal.y, currentLocal.y)))
        marqueeView.show(in: NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))

        let swept = TrackSelectionLogic.sweptRowRange(minY: minY, maxY: maxY, rowHeight: rowHeight, count: tracks.count)
        let sweptIDs = Set(swept.map { Array(tracks[$0]).compactMap(\.id) } ?? [])
        let startAnchor = downTrackID ?? swept.flatMap { tracks[$0.lowerBound].id }
        selection?.applyMarquee(sweptIDs: sweptIDs, baseSelection: baseSelection, modifiers: modifiers, startAnchor: startAnchor)
    }

    private func startAutoScrollTimer() {
        stopAutoScroll()
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.autoScrollTick()
            }
        }
    }

    private func autoScrollTick() {
        guard mode == .marqueeSelecting, let scrollView = enclosingScrollView else { return }
        let clipView = scrollView.contentView
        let viewport = convert(clipView.bounds, from: clipView)
        let curInSelf = convert(lastDragWindowPoint, from: nil)
        let margin: CGFloat = 32
        var scrolled = false

        if curInSelf.y < viewport.minY + margin && viewport.minY > 0 {
            let speed = max(2, min(18, (viewport.minY + margin - curInSelf.y) * 0.45))
            scrollToVisible(NSRect(x: 0, y: max(0, viewport.minY - speed), width: 1, height: 1))
            scrolled = true
        } else if curInSelf.y > viewport.maxY - margin && viewport.maxY < bounds.height {
            let speed = max(2, min(18, (curInSelf.y - (viewport.maxY - margin)) * 0.45))
            scrollToVisible(NSRect(x: 0, y: min(bounds.height - 1, viewport.maxY + speed - 1), width: 1, height: 1))
            scrolled = true
        }

        if scrolled {
            updateMarquee(to: convert(lastDragWindowPoint, from: nil))
        }
    }
}

struct TrackRow: View {
    var track: Track
    var index: Int
    var style: TrackList.Style
    var isSelected: Bool
    var showsQuality = false
    var showsFavouriteDate = false
    var isCompact = false
    /// Fixed height from the list, so offscreen rows can be reserved without building them.
    var rowHeight: CGFloat = 0
    /// Songs the "⋯" menu acts on: the multi-selection when this row is part of it, otherwise this song.
    var menuTracks: () -> [Track] = { [] }
    var contextAlbumKey: String? = nil
    var qualityFrames: QualityButtonFrames? = nil
    /// Starts playback at this row (queueing the rest of the list).
    var onPlay: () -> Void
    @Environment(AppModel.self) private var model
    @State private var isHovering = false
    @State private var isHoveringPlayCell = false

    static let playCellWidth: CGFloat = 34
    static let rowLeadingPadding: CGFloat = 10

    private func playOrToggle(isCurrent: Bool) {
        if isCurrent { model.player.togglePlayPause() } else { onPlay() }
    }

    /// The play strip is an overlay with its own hover tracking; while the pointer is on it the row's own hover reports
    /// false, so the row counts as hovered when either one is.
    private var isRowHovered: Bool { isHovering || isHoveringPlayCell }

    /// Width of the leading play target: padding plus the number column (albums) or the song's cover (playlists).
    private var playTargetWidth: CGFloat {
        Self.rowLeadingPadding + (style == .album ? Self.playCellWidth : Self.artworkSize)
    }

    static let artworkSize: CGFloat = 34

    var body: some View {
        let isCurrent = model.player.current?.id == track.id
        let isPlaying = isCurrent && model.player.state == .playing
        HStack(spacing: 12) {
            // Icons only; the click target is the full-height leading strip overlaid on the row (see below).
            if style == .album {
                ZStack {
                    if isRowHovered {
                        Image(systemName: isCurrent && isPlaying ? "pause.fill" : "play.fill")
                            .foregroundStyle(isCurrent ? Color.brand : .primary)
                    } else if isCurrent {
                        Image(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                            .foregroundStyle(Color.brand)
                            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                    } else {
                        Text(track.trackNumber.map(String.init) ?? "")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 12).monospacedDigit())
                .frame(width: Self.playCellWidth, height: 22)
                .background {
                    Circle()
                        .fill(.primary.opacity(isHoveringPlayCell ? 0.1 : 0))
                        .frame(width: 26, height: 26)
                }
            } else {
                // Playlists: play / pause (on hover) and the playing speaker sit on the song's cover.
                ArtworkImage(hash: track.artworkHash, size: .small, cornerRadius: 4)
                    .frame(width: Self.artworkSize, height: Self.artworkSize)
                    .overlay {
                        CoverPlayOverlay(isRowHovered: isRowHovered, isTargetHovered: isHoveringPlayCell,
                                         isCurrent: isCurrent, isPlaying: isPlaying)
                    }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(.system(size: isCompact ? 12 : 13, weight: isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                // A compilation's songs name their artists even without an album artist set.
                if style == .playlist || (track.artist != nil && track.artist != track.albumArtist && (track.albumArtist != nil || track.isCompilation)) {
                    Text(style == .playlist ? "\(track.displayArtist) — \(track.displayAlbum)" : track.displayArtist)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if showsQuality {
                AudioQualityButton(track: track, isMini: true, isCompactText: true)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TrackList.coordinateSpaceName)) } action: { frame in
                        if let id = track.id { qualityFrames?.frames[id] = frame }
                    }
            }
            if showsFavouriteDate, let date = track.dateFavourited {
                FavouriteDateLabel(date: date)
                    .font(.system(size: 11))
            }
            if track.isLoved {
                Image(systemName: "heart.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.pink)
            }
            Text(formatDuration(track.duration))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            // Always visible, with a hover container: a control that only appears on hover is hard to discover.
            TrackMenuButton(tracks: menuTracks, contextAlbumKey: contextAlbumKey)
        }
        .padding(.horizontal, Self.rowLeadingPadding)
        .padding(.vertical, isCompact ? 5 : (style == .album ? 9 : 6))
        .frame(height: rowHeight > 0 ? rowHeight : nil)
        .background(isSelected ? Color.brand.opacity(0.18) : (isRowHovered ? Color.primary.opacity(0.05) : .clear), in: .rect(cornerRadius: 6))
        .onHover { isHovering = $0 }
        // Play target: the row's whole leading strip (padding + icon column or cover, full row height). A real view rather
        // than an enlarged contentShape, which SwiftUI does not hit test outside the view's own frame. Single clicks are
        // handled by `TrackListGestureView` so drags from the cover still export files cleanly.
        .overlay(alignment: .leading) {
            Color.clear
                .frame(width: playTargetWidth)
                .contentShape(.rect)
                .onHover { isHoveringPlayCell = $0 }
                .help(isCurrent && isPlaying ? "Pause" : "Play")
                .accessibilityElement()
                .accessibilityLabel(isCurrent && isPlaying ? "Pause" : "Play \(track.title)")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { playOrToggle(isCurrent: isCurrent) }
                #if DEBUG
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if let id = track.id { DebugHitTargets.playCells[id] = frame }
                }
                #endif
        }
    }
}

/// Play / pause and the playing speaker drawn over a song's cover (playlist rows, Up Next): play or pause while the row
/// is hovered, the animated speaker on the current song otherwise.
struct CoverPlayOverlay: View {
    var isRowHovered: Bool
    /// The pointer is on the play target itself: the scrim darkens a little.
    var isTargetHovered: Bool
    var isCurrent: Bool
    var isPlaying: Bool
    var cornerRadius: CGFloat = 4

    var body: some View {
        if isRowHovered || isCurrent {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(.black.opacity(isTargetHovered ? 0.55 : 0.4))
                Group {
                    if isRowHovered {
                        Image(systemName: isCurrent && isPlaying ? "pause.fill" : "play.fill")
                    } else {
                        Image(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            }
            .allowsHitTesting(false)
        }
    }
}

/// "⋯" button opening the same menu as a right click.
struct TrackMenuButton: View {
    var tracks: () -> [Track]
    var contextAlbumKey: String? = nil
    /// A 16 pt hit target for dense rows (the songs table), instead of the 22 pt one.
    var isCompact = false
    @State private var isHovering = false

    var body: some View {
        Menu {
            TrackContextMenu(tracks: tracks(), contextAlbumKey: contextAlbumKey)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: isCompact ? 11 : 13, weight: .semibold))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .frame(width: isCompact ? 16 : 22, height: isCompact ? 16 : 22)
                .background(Circle().fill(.primary.opacity(isHovering ? 0.1 : 0)))
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovering = $0 }
        .help("More actions (or right-click the song)")
        .accessibilityLabel("More")
        #if DEBUG
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if let id = tracks().first?.id { DebugHitTargets.menuButtons[id] = frame }
        }
        #endif
    }
}

struct TrackContextMenu: View {
    var tracks: [Track]
    /// Album page the menu is shown on, if any: "Go to Album" is left out there.
    var contextAlbumKey: String? = nil
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Play") { model.play(tracks) }
        Button("Play Next") { model.playNext(tracks) }
        Button("Mix Next" + model.shortcuts.hint(.mixNext)) { model.mixNext(tracks) }
        Button("Start Auto Mix") { model.mix(tracks) }
        Button("Add to Up Next") { model.addToUpNext(tracks) }
        Divider()
        if tracks.count == 1, let track = tracks.first {
            Button((track.isLoved ? "Undo Love" : "Love") + model.shortcuts.hint(.love)) { model.toggleLoved(track) }
        }
        Menu("Add to Playlist") {
            Button("New Playlist") { model.newPlaylist(with: tracks) }
            Divider()
            ForEach(model.playlists.filter { !$0.isSmart }) { playlist in
                Button(playlist.name) { model.add(tracks, to: playlist) }
            }
        }
        Divider()
        // Only when every song shares the artist or album.
        if let artist = Set(tracks.map(\.artistPageName)).onlyElement, let artist {
            Button("Go to Artist") { model.showArtist(artist) }
        }
        if let albumKey = Set(tracks.map(\.albumKey)).onlyElement, albumKey != contextAlbumKey {
            Button("Go to Album") { model.showAlbum(albumKey: albumKey) }
        }
        Divider()
        Button("Get Info…") { model.getInfo(tracks) }
        if tracks.count == 1, let track = tracks.first {
            Button("Credits…") { model.creditsTrack = track }
            Button("Detect BPM & Key") { model.detectBPM(for: track) }
                .disabled(track.gridLocked == true)
            Button("Edit Beat Grid…") { model.gridEditorTrack = track }
        }
        Button("Fix Metadata…") { model.metadata.review(tracks) }
        Button("Show in Finder") { model.showInFinder(tracks) }
        SendToMenu(source: .tracks(tracks))
    }
}

/// Missing dates stay at the end even when switching from newest to oldest.
struct FavouriteDateComparator: SortComparator {
    var order: SortOrder = .reverse

    func compare(_ lhs: Date?, _ rhs: Date?) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (left?, right?): order == .reverse ? right.compare(left) : left.compare(right)
        case (nil, nil): .orderedSame
        case (nil, _): .orderedDescending
        case (_, nil): .orderedAscending
        }
    }
}

struct FavouriteDateLabel: View {
    let date: Date

    var body: some View {
        Text(date, format: .dateTime.day().month(.abbreviated).year())
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .help(date.formatted(date: .long, time: .shortened))
            .accessibilityLabel("Favourited \(date.formatted(date: .long, time: .shortened))")
    }
}

extension Track {
    var dateFavourited: Date? { isLoved ? lovedAt : nil }

    /// Name of the song's page under Artists (album artist first, as the Artists list groups them). Nil for
    /// compilations, which are not listed under an artist.
    var artistPageName: String? {
        guard !isCompilation else { return nil }
        for name in [albumArtist, artist] {
            if let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        }
        return "Unknown Artist"
    }
}

extension Set {
    /// The element when the set has exactly one.
    var onlyElement: Element? { count == 1 ? first : nil }
}

/// "Play Next" and "Add to Up Next" for an album or playlist menu.
struct QueueMenuItems: View {
    var source: AppModel.SongSource
    var orderedTracks: [Track]? = nil
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            if let orderedTracks { model.playNext(orderedTracks) } else { model.enqueue(source, next: true) }
        }
        Button("Add to Up Next", systemImage: "text.line.last.and.arrowtriangle.forward") {
            if let orderedTracks { model.addToUpNext(orderedTracks) } else { model.enqueue(source, next: false) }
        }
        SendToMenu(source: source.sendSource)
    }
}
