import AppKit
import BeatKit
import struct GRDB.ValueObservation
import LibraryKit
import MetadataKit
import PlayerCore
import SwiftUI

/// Artists, or the composers classical albums are listed under.
enum ArtistKind: Hashable {
    case artists, composers

    var title: String { self == .artists ? "Artists" : "Composers" }
}

/// The artist list, a column of its own between the sidebar and the page (like Music). Side by side in one column, the
/// two scroll views under the same toolbar made it flicker whenever the page redrew while scrolled. The same list shows
/// the composers on the Composers page.
struct ArtistListColumn: View {
    var kind: ArtistKind
    @Environment(AppModel.self) private var model
    @State private var artists: [ArtistSummary] = []
    /// Artist photos by lowercased name (artists looked up so far).
    @State private var photos: [String: String] = [:]

    var body: some View {
        @Bindable var model = model
        // Custom list instead of List(selection:): setting the initial selection while an outline table loads its
        // rows crashes SwiftUI (AttributeGraph precondition) when the window is not key.
        SelectableList(items: artists, id: \.name, selection: kind == .artists ? $model.selectedArtist : $model.selectedComposer,
                       scrollsToSelection: true) { artist in
            HStack(spacing: 10) {
                // The artist's photo when known, otherwise one of their album covers; a symbol for Compilations.
                Group {
                    if artist.isCompilations {
                        CompilationsArtwork()
                    } else {
                        ArtworkImage(hash: photos[artist.name.lowercased()] ?? artist.artworkHash, size: .small, cornerRadius: 20)
                    }
                }
                .frame(width: 40, height: 40)
                .clipShape(.circle)
                VStack(alignment: .leading) {
                    Text(artist.displayName).lineLimit(1)
                    Text(artist.albumCount == 1 ? "1 album" : "\(artist.albumCount) albums")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
        .navigationTitle(kind.title)
        // Compilations first, like Music, when the library has any: their songs are not under their own artists.
        .observing(model.database, id: kind, { [kind] db in
            if kind == .composers { return try LibraryDatabase.composers(db) }
            return try [LibraryDatabase.compilations(db, includingComposerAlbums: false)].compactMap { $0 }
                + LibraryDatabase.artists(db, includingComposerAlbums: false)
        }) { value in
            artists = value
            if kind == .composers {
                if let wanted = model.selectedComposer, !value.contains(where: { $0.name == wanted }) {
                    model.selectedComposer = value.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }?.name
                }
                if model.selectedComposer == nil { model.selectedComposer = value.first?.name }
                return
            }
            // Names coming from other pages may differ in case from the grouped artist name, and a compilation's
            // "Various Artists" (an album page's artist link) means the compilations entry. A classical performer
            // (opened from an album page) is not in the list but keeps their page.
            if let wanted = model.selectedArtist, !value.contains(where: { $0.name == wanted }) {
                let match = value.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }?.name
                    ?? (wanted.caseInsensitiveCompare("Various Artists") == .orderedSame ? value.first(where: \.isCompilations)?.name : nil)
                if let match {
                    model.selectedArtist = match
                } else if (try? model.database.writer.read({ try LibraryDatabase.hasArtist($0, named: wanted) })) != true {
                    model.selectedArtist = nil
                }
            }
            if model.selectedArtist == nil { model.selectedArtist = value.first?.name }
        }
        .observing(model.database, id: "photos", { db in
            try LibraryDatabase.allArtistInfo(db).compactMap { row -> (String, String)? in
                (try? JSONDecoder().decode(ArtistInfo.self, from: row.data))?.imageHash.map { (row.artistKey, $0) }
            }
        }) { pairs in
            photos = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        }
    }
}

/// The Artists (or Composers) page: the one chosen in the list column.
struct ArtistsView: View {
    var kind: ArtistKind
    @Environment(AppModel.self) private var model

    var body: some View {
        let selected = kind == .artists ? model.selectedArtist : model.selectedComposer
        Group {
            if let selected {
                ArtistDetailView(artist: selected, kind: kind)
            } else if kind == .composers {
                ContentUnavailableView("Select a Composer", systemImage: "music.quarternote.3")
            } else {
                ContentUnavailableView("Select an Artist", systemImage: "music.microphone")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(selected.map(ArtistSummary.displayName) ?? kind.title)
    }
}

struct ArtistDetailView: View {
    var artist: String
    var kind: ArtistKind = .artists
    @Environment(AppModel.self) private var model
    @State private var albums: [ArtistAlbum] = []
    @State private var info: ArtistInfo?
    @State private var pageWidth: CGFloat = 900
    @State private var trackSelection = TrackSelectionModel()
    @State private var selectAllToken = UUID()
    @State private var pageTracksBox = ArtistPageTracksBox()

    /// One of the artist's albums with its songs.
    struct ArtistAlbum: Identifiable, Sendable {
        var album: AlbumSummary
        var tracks: [Track]
        var id: String { album.albumKey }
    }

    /// The artist's photo, or their first album's cover until a photo is known.
    private var headerImage: String? { info?.imageHash ?? albums.first?.album.artworkHash }
    /// The compilations entry: various-artists albums, with no artist info to look up.
    private var isCompilations: Bool { artist == ArtistSummary.compilations }
    private var allTracks: [Track] { albums.flatMap(\.tracks) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                // Side by side when there is room, stacked in narrow windows. Decided from the page width, not with
                // ViewThatFits: that re-measured (and rebuilt) the large photo on every layout pass, such as hovering a
                // song, and the toolbar's glass flickered as it re-sampled the page.
                // The header never asks for more width than the page has: its minimum width resized the page, which
                // switched the layout back and forth until AppKit gave up, in a window at its minimum size.
                Group {
                    if pageWidth >= 760 {
                        HStack(alignment: .bottom, spacing: 28) {
                            photo
                            title
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 20) {
                            photo
                            title
                        }
                    }
                }
                .frame(minWidth: 0, alignment: .leading)
                // Each album like Music's artist pages: cover on the left, its songs on the right.
                LazyVStack(alignment: .leading, spacing: 44) {
                    ForEach(albums) { entry in
                        ArtistAlbumSection(album: entry.album, tracks: entry.tracks, showsPerformer: kind == .composers,
                                           trackSelection: trackSelection, allArtistTracks: allTracks)
                    }
                }
            }
            .padding(28)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .observing(model.database, id: "\(kind)-\(artist)", { [artist, kind] db in
            // A composer's page has their part of each album (a recital's other composers are on their own pages).
            if kind == .composers {
                return try LibraryDatabase.albums(db, composer: artist).map { album in
                    ArtistAlbum(album: album, tracks: try LibraryDatabase.tracks(db, albumKey: album.albumKey, composer: artist))
                }
            }
            return try LibraryDatabase.albums(db, sort: .year, artist: artist).map { album in
                ArtistAlbum(album: album, tracks: try LibraryDatabase.tracks(db, albumKey: album.albumKey))
            }
        }) { loaded in
            albums = loaded
            let flattened = loaded.flatMap(\.tracks)
            pageTracksBox.tracks = flattened
            trackSelection.prune(validIDs: Set(flattened.compactMap(\.id)))
        }
        .onChange(of: "\(kind)-\(artist)") { _, _ in
            trackSelection.clear()
        }
        .onAppear {
            pageTracksBox.tracks = allTracks
            ActiveSongSelectionCoordinator.shared.isNowPlayingVisible = { [weak model] in
                model?.isShowingNowPlaying == true
            }
            ActiveSongSelectionCoordinator.shared.register(id: selectAllToken) {
                let orderedIDs = pageTracksBox.tracks.compactMap(\.id)
                guard !orderedIDs.isEmpty else { return false }
                trackSelection.selectAll(orderedIDs: orderedIDs)
                return true
            }
        }
        .onDisappear {
            ActiveSongSelectionCoordinator.shared.unregister(id: selectAllToken)
        }
        .observing(model.database, id: "info-\(artist)", { [artist] db in try LibraryDatabase.artistInfo(db, name: artist)?.data }) { data in
            info = data.flatMap { try? JSONDecoder().decode(ArtistInfo.self, from: $0) }
        }
        .task(id: artist) {
            if !isCompilations { await model.metadata.loadArtistInfo(name: artist) }
        }
    }

    private var photo: some View {
        VStack(spacing: 6) {
            Group {
                if isCompilations {
                    CompilationsArtwork()
                } else {
                    ArtworkImage(hash: headerImage, size: .large, cornerRadius: 0)
                }
            }
            .frame(width: 220, height: 220)
            .clipShape(.circle)
                .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            if info?.imageHash != nil, let url = info?.about?.url {
                // Commons photos have various open licenses: credit and link to the source article.
                Link("Photo: Wikimedia Commons", destination: url)
                    .font(.system(size: 10))
                    // A credit worth reading and following, not decoration.
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ArtistSummary.displayName(artist))
                .font(.system(size: 34, weight: .bold))
                .lineLimit(2)
            let songs = allTracks.count
            Text("\(albums.count == 1 ? "1 album" : "\(albums.count) albums"), \(songs == 1 ? "1 song" : "\(songs) songs")")
                .foregroundStyle(.secondary)
            if let about = info?.about {
                AboutExcerpt(about: about)
            } else if model.metadata.artistInfoInFlight.contains(artist) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Looking up artist info…")
                }
                .font(.system(size: 11))
                // A status message to read, not decoration.
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button { model.play(allTracks) } label: { Label("Play", systemImage: "play.fill") }
                    .glassProminentButtonStyle()
                Button { model.play(allTracks, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                    .glassButtonStyle()
            }
            .controlSize(.large)
            .disabled(albums.isEmpty)
            .padding(.top, 4)
        }
        .padding(.bottom, 24)
    }
}

/// An album on its artist's page: the cover on the left; title, genre and year, actions and the songs on the right
/// (stacked under the cover when the page is narrow).
/// The picture of the Compilations entry: stacked albums on the app's color, sized to whatever frame it gets.
struct CompilationsArtwork: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(colors: [Color.brand.opacity(0.95), Color.brand.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "rectangle.stack.fill")
                    .font(.system(size: proxy.size.width * 0.42, weight: .medium))
                    .foregroundStyle(.white)
            }
        }
        .accessibilityLabel("Compilations")
    }
}

@MainActor
private final class ArtistPageTracksBox {
    var tracks: [Track] = []
}

private struct ArtistAlbumSection: View {
    var album: AlbumSummary
    var tracks: [Track]
    /// On a composer's page: who plays it (the album's artist), to tell the recordings apart.
    var showsPerformer = false
    var trackSelection: TrackSelectionModel? = nil
    var allArtistTracks: [Track]? = nil
    @Environment(AppModel.self) private var model
    @State private var width: CGFloat = 900

    var body: some View {
        let sideBySide = width >= 720
        let coverSize = sideBySide ? min(320, width * 0.32) : min(260, width)
        Group {
            if sideBySide {
                HStack(alignment: .top, spacing: 32) {
                    cover(coverSize)
                    details
                }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    cover(coverSize)
                    details
                }
            }
        }
        // Like the page header: the layout must not widen what it is measured from.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func cover(_ size: CGFloat) -> some View {
        NavigationLink(value: AppModel.Route.album(album)) {
            ArtworkImage(hash: album.artworkHash, size: .large, cornerRadius: 8)
                .frame(width: size, height: size)
                .shadow(color: .black.opacity(0.25), radius: 10, y: 5)
        }
        .buttonStyle(.plain)
        .albumDraggable(album, model: model)
        .help("Show \(album.title)")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    NavigationLink(value: AppModel.Route.album(album)) {
                        Text(album.title)
                            .font(.system(size: 22, weight: .bold))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    if showsPerformer {
                        ArtistLink(name: album.artist)
                            .font(.system(size: 15))
                    }
                    let subtitle = [album.genre, album.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) {
                    Button { model.playAlbum(album) } label: { Image(systemName: "play.fill").frame(width: 18, height: 18) }
                        .help("Play")
                    Button { model.playAlbum(album, shuffle: true) } label: { Image(systemName: "shuffle").frame(width: 18, height: 18) }
                        .help("Shuffle")
                    Menu {
                        QueueMenuItems(source: .album(album.albumKey))
                        Divider()
                        Button("Get Info…") { model.getInfo(albumKey: album.albumKey) }
                        Button("Fix Metadata…") { model.metadata.review(tracks) }
                        Button("Show in Finder") { model.showInFinder(tracks) }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 18, height: 18)
                    }
                    .menuIndicator(.hidden)
                    .help("More")
                }
                .glassButtonStyle()
                .buttonBorderShape(.circle)
            }
            Divider()
            TrackList(tracks: tracks, style: .album, albumKey: album.albumKey,
                      sharedSelection: trackSelection, allPageTracks: allArtistTracks,
                      registersSelectAll: trackSelection == nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SongsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var tracks: [Track] = []
    @State private var selection: Set<Track.ID> = []
    @State private var sortOrder = [KeyPathComparator(\Track.title, comparator: .localizedStandard)]
    /// The order `tracks` is in, to tell a new sort from a library change.
    @State private var shownOrder: [KeyPathComparator<Track>]?

    var body: some View {
        Table(tracks, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("") { track in
                // A narrow leading strip: what the row is doing, at a glance.
                Group {
                    if model.player.current?.id == track.id {
                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.brand)
                    } else if track.isLoved {
                        Image(systemName: "heart.fill").foregroundStyle(.pink)
                    }
                }
                .font(.system(size: 10))
                .frame(height: 16)
                .accessibilityLabel(model.player.current?.id == track.id ? "Playing" : track.isLoved ? "Loved" : "")
            }
            .width(14)
            TableColumn("Title", value: \.title, comparator: .localizedStandard) { track in
                SongTitleCell(track: track, isPlaying: model.player.current?.id == track.id,
                              isSelected: selection.contains(track.id)) { menuTracks(for: track) }
            }
            .width(min: 160, ideal: 280)
            TableColumn("Artist", value: \.displayArtist, comparator: .localizedStandard) { track in
                Text(track.displayArtist).foregroundStyle(.secondary).lineLimit(1).frame(height: 16)
            }
            .width(min: 100, ideal: 180)
            TableColumn("Album", value: \.displayAlbum, comparator: .localizedStandard) { track in
                Text(track.displayAlbum).foregroundStyle(.secondary).lineLimit(1).frame(height: 16)
            }
            .width(min: 100, ideal: 180)
            TableColumn("Date Favourited", value: \.dateFavourited, comparator: FavouriteDateComparator()) { track in
                if let date = track.dateFavourited {
                    FavouriteDateLabel(date: date).frame(height: 16)
                }
            }
            .width(min: 120, ideal: 130)
            TableColumn("Genre") { track in
                // Genre is information people scan for; tertiary was too faint on both appearances.
                Text(track.genre ?? "").foregroundStyle(.secondary).lineLimit(1).frame(height: 16)
            }
            .width(min: 60, ideal: 100)
            TableColumn("Tempo") { track in
                // BPM and Camelot key together, for mixing at a glance; empty until detected.
                let key = track.keyTonic.map { MusicalKey(tonic: $0, isMinor: track.keyMinor ?? false) }
                Text([track.bpm.map(String.init), key?.camelot].compactMap { $0 }.joined(separator: " · "))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(height: 16)
            }
            .width(min: 56, ideal: 76)
            TableColumn("Time", value: \.duration) { track in
                Text(formatDuration(track.duration)).monospacedDigit().foregroundStyle(.secondary).frame(height: 16)
            }
            .width(54)
            TableColumn("Plays", value: \.playCount) { track in
                Text(track.playCount == 0 ? "" : "\(track.playCount)").monospacedDigit()
                    .foregroundStyle(.secondary).frame(height: 16)
            }
            .width(40)
            TableColumn("Quality", value: \.qualityRank) { track in
                let spec = track.audioSpec
                HStack(spacing: 5) {
                    QualityBadge(tier: spec.tier, isMini: true)
                    Text(spec.compactText)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .frame(height: 16)
            }
            .width(min: 130, ideal: 170)
        }
        // Denser rows than the default table, closer to Music's song list.
        .font(.system(size: 12))
        .environment(\.defaultMinListRowHeight, 18)
        .alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: Track.ID.self) { ids in
            TrackContextMenu(tracks: tracks.filter { ids.contains($0.id) })
        } primaryAction: { ids in
            if let first = ids.first, let index = tracks.firstIndex(where: { $0.id == first }) {
                model.play(tracks, startAt: index)
            }
        }
        .navigationTitle("Songs")
        .navigationSubtitle("\(tracks.count) songs")
        .background(
            SongsTableInteractionBridge(
                tracks: tracks,
                selection: $selection,
                accentColor: NSColor(theme.brand),
                isNowPlayingVisible: { [weak model] in model?.isShowingNowPlaying == true },
                artworkImage: { [weak model] hash in
                    if let cached = ArtworkLoader.shared.cached(hash: hash, size: .small) { return cached }
                    guard let model else { return nil }
                    return NSImage(contentsOf: model.artwork.url(for: hash, size: .small))
                },
                onPlayIndex: { index in
                    guard tracks.indices.contains(index) else { return }
                    model.play(tracks, startAt: index)
                }
            )
            .frame(width: 0, height: 0)
        )
        .task(id: sortOrder) { [sortOrder] in await observeSongs(order: sortOrder) }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: DebugHitTargets.sortSongs)) { note in
            let order: [KeyPathComparator<Track>] = switch note.object as? String {
            case "artist": [KeyPathComparator(\Track.displayArtist, comparator: .localizedStandard)]
            case "album": [KeyPathComparator(\Track.displayAlbum, comparator: .localizedStandard)]
            case "time": [KeyPathComparator(\Track.duration)]
            case "plays": [KeyPathComparator(\Track.playCount, order: .reverse)]
            case "favourited": [KeyPathComparator(\Track.dateFavourited, comparator: FavouriteDateComparator())]
            case "favourited-asc": [KeyPathComparator(\Track.dateFavourited, comparator: FavouriteDateComparator(order: .forward))]
            case "quality": [KeyPathComparator(\Track.qualityRank)]
            case "title-desc": [KeyPathComparator(\Track.title, comparator: .localizedStandard, order: .reverse)]
            default: [KeyPathComparator(\Track.title, comparator: .localizedStandard)]
            }
            // The notification can arrive while the table processes its own delegate callbacks: change the
            // sort on the next run loop turn, not inside one.
            DispatchQueue.main.async { sortOrder = order }
        }
        #endif
    }

    /// The selected songs when `track` is part of a multi-selection, otherwise just `track`.
    private func menuTracks(for track: Track) -> [Track] {
        guard selection.contains(track.id), selection.count > 1 else { return [track] }
        return tracks.filter { selection.contains($0.id) }
    }

    /// Coalesce writes before fetching and sorting the library. An initial notification loads the table
    /// immediately, including on a new sort. Writes during the read or cooldown leave one pending refresh.
    private func observeSongs(order: [KeyPathComparator<Track>]) async {
        let writer = model.database.writer
        var failures = 0
        while !Task.isCancelled && sortOrder == order {
            let changes = ValueObservation.tracking(region: Track.all()) { _ in () }
                .values(in: writer, bufferingPolicy: .bufferingNewest(1))
            do {
                for try await _ in changes {
                    try Task.checkCancellation()
                    let nextRead = ContinuousClock.now.advanced(by: .seconds(3))
                    let value = try await writer.read { db in
                        try LibraryDatabase.allTracks(db).sorted(using: order)
                    }
                    await Task.yield()
                    guard !Task.isCancelled, sortOrder == order else { return }
                    failures = 0
                    await show(value, order: order)
                    // A steady stream of analysis writes cannot reset this deadline and starve the table.
                    try await Task.sleep(until: nextRead, clock: .continuous)
                }
                return
            } catch {
                guard !Task.isCancelled else { return }
                failures += 1
                NSLog("nu-music: unable to refresh Songs: %@", error.localizedDescription)
                guard failures < 3 else {
                    model.errorMessage = error.localizedDescription
                    return
                }
                do { try await Task.sleep(for: .milliseconds(300 * failures)) }
                catch { return }
            }
        }
    }

    /// Refill on a new sort across two turns. Otherwise AppKit moves every individual row.
    private func show(_ value: [Track], order: [KeyPathComparator<Track>]) async {
        #if DEBUG
        DebugHitTargets.songsUpdates += 1
        #endif
        let isNewOrder = shownOrder != nil && shownOrder != order
        shownOrder = order
        guard isNewOrder, !tracks.isEmpty else {
            tracks = value
            return
        }
        let kept = selection
        tracks = []
        await Task.yield()
        guard !Task.isCancelled, sortOrder == order else { return }
        tracks = value
        selection = kept
    }
}

/// Title cell of the Songs table, with the "⋯" menu at its trailing edge (shown on hover or selection).
private struct SongTitleCell: View {
    var track: Track
    var isPlaying: Bool
    var isSelected: Bool
    var menuTracks: () -> [Track]
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            // No cover per row here: 77k rows of artwork decoding is what made scrolling stutter.
            Text(track.title)
                .fontWeight(isPlaying ? .semibold : .regular)
                .foregroundStyle(isPlaying ? Color.brand : .primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            // Built only when shown: a menu in every row makes fast scrolling stutter (each new row would create one).
            if isHovering || isSelected {
                TrackMenuButton(tracks: menuTracks, isCompact: true)
            }
        }
        .frame(height: 16)
        // Table cells size to their content; fill the column so the button sits at its trailing edge.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onHover { hovering in
            // Hovering swaps the cell's contents (the menu button appears): doing that inside the table's
            // tracking callback can re-enter its delegate, so it lands on the next run loop turn.
            DispatchQueue.main.async {
                guard isHovering != hovering else { return }
                isHovering = hovering
            }
        }
    }
}

/// The genre list, a column of its own (like the artist list).
struct GenreListColumn: View {
    @Environment(AppModel.self) private var model
    @State private var genres: [String] = []

    var body: some View {
        @Bindable var model = model
        SelectableList(items: genres, id: \.self, selection: $model.selectedGenre) { genre in
            Text(genre)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
        }
        .navigationTitle("Genres")
        .observing(model.database, id: 0, { try LibraryDatabase.genres($0) }) { value in
            genres = value
            if model.selectedGenre == nil || !value.contains(model.selectedGenre ?? "") { model.selectedGenre = value.first }
        }
    }
}

/// The Genres page: the songs of the genre chosen in the list column.
struct GenresView: View {
    @Environment(AppModel.self) private var model
    @State private var tracks: [Track] = []

    var body: some View {
        let selected = model.selectedGenre
        ScrollView {
            if let selected {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(selected).font(.system(size: 28, weight: .bold))
                        Spacer()
                        Button { model.play(tracks, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                            .glassProminentButtonStyle()
                    }
                    TrackList(tracks: tracks, style: .playlist)
                        .id(selected)
                }
                .padding(24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(selected ?? "Genres")
        .observing(model.database, id: selected, { [selected] db in
            guard let selected else { return [] }
            return try LibraryDatabase.tracks(db, genre: selected)
        }) { tracks = $0 }
    }
}

/// Lightweight single-selection list with sidebar-style highlighting.
struct SelectableList<Item, ID: Hashable, Row: View>: View {
    var items: [Item]
    var id: KeyPath<Item, ID>
    @Binding var selection: ID?
    /// Scrolls the selected row into view when the selection is set from elsewhere (e.g. opening an artist).
    var scrollsToSelection = false
    @ViewBuilder var row: (Item) -> Row

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(items, id: id) { item in
                        let isSelected = selection == item[keyPath: id]
                        row(item)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(isSelected ? Color.brand.opacity(0.25) : .clear, in: .rect(cornerRadius: 8))
                            .contentShape(.rect)
                            .onTapGesture { selection = item[keyPath: id] }
                    }
                }
                .padding(8)
            }
            .onChange(of: items.count, initial: true) {
                if scrollsToSelection, let selection { proxy.scrollTo(selection, anchor: .center) }
            }
        }
    }
}

/// Bridges AppKit multi-selection (Command/Shift-click, Command+A, rubber-band marquee) and external/internal multi-file
/// dragging onto SwiftUI's `Table` in `SongsView` without replacing its virtualized data source or delegate.
private struct SongsTableInteractionBridge: NSViewRepresentable {
    var tracks: [Track]
    @Binding var selection: Set<Track.ID>
    var accentColor: NSColor
    var isNowPlayingVisible: () -> Bool
    var artworkImage: (String) -> NSImage?
    var onPlayIndex: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.coordinator = context.coordinator
        sync(context.coordinator, view: view)
        return view
    }

    func updateNSView(_ view: BridgeView, context: Context) {
        view.coordinator = context.coordinator
        sync(context.coordinator, view: view)
        context.coordinator.attachIfNeeded(from: view)
    }

    static func dismantleNSView(_ view: BridgeView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    private func sync(_ coordinator: Coordinator, view: BridgeView) {
        coordinator.tracks = tracks
        coordinator.selectionBinding = $selection
        coordinator.accentColor = accentColor
        coordinator.isNowPlayingVisible = isNowPlayingVisible
        coordinator.artworkImage = artworkImage
        coordinator.onPlayIndex = onPlayIndex
        coordinator.marqueeView.accentColor = accentColor
    }

    @MainActor
    final class BridgeView: NSView {
        weak var coordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                coordinator?.teardown()
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil else { return }
                    self.coordinator?.attachIfNeeded(from: self)
                }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var tracks: [Track] = []
        var selectionBinding: Binding<Set<Track.ID>>
        var accentColor: NSColor = .controlAccentColor
        var isNowPlayingVisible: () -> Bool = { false }
        var artworkImage: ((String) -> NSImage?)?
        var onPlayIndex: ((Int) -> Void)?

        let marqueeView = MarqueeSelectionView()
        private let selectAllToken = UUID()
        private let draggingSource = TrackDraggingSource()
        private weak var tableView: NSTableView?
        private var mouseMonitor: Any?
        private var autoScrollTimer: Timer?

        private var isTracking = false
        private var didStartDrag = false
        private var isMarquee = false
        private var downEvent: NSEvent?
        private var downPoint: NSPoint = .zero
        private var lastWindowPoint: NSPoint = .zero
        private var downRow = -1
        private var modifiers: TrackClickModifiers = .none
        private var wasRowSelected = false
        private var baseIndexes = IndexSet()
        private var anchorRow: Int?

        init(selection: Binding<Set<Track.ID>>) {
            self.selectionBinding = selection
        }

        func attachIfNeeded(from anchor: BridgeView) {
            guard anchor.window != nil else { return }
            if tableView == nil || tableView?.window !== anchor.window {
                tableView = Self.findTable(from: anchor)
            }
            guard let tableView else { return }
            if marqueeView.superview !== tableView {
                marqueeView.removeFromSuperview()
                marqueeView.accentColor = accentColor
                tableView.addSubview(marqueeView)
            }
            ActiveSongSelectionCoordinator.shared.isNowPlayingVisible = isNowPlayingVisible
            ActiveSongSelectionCoordinator.shared.register(id: selectAllToken, windowNumber: anchor.window?.windowNumber) { [weak self] in
                self?.performSelectAll() ?? false
            }
            installMonitorIfNeeded()
        }

        func teardown() {
            stopAutoScroll()
            marqueeView.hide()
            marqueeView.removeFromSuperview()
            ActiveSongSelectionCoordinator.shared.unregister(id: selectAllToken)
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
                self.mouseMonitor = nil
            }
            isTracking = false
            didStartDrag = false
            isMarquee = false
            downEvent = nil
            tableView = nil
        }

        private func installMonitorIfNeeded() {
            guard mouseMonitor == nil else { return }
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                self?.handleMouseEvent(event) ?? event
            }
        }

        private func performSelectAll() -> Bool {
            guard let tableView, tableView.window != nil, !tracks.isEmpty else { return false }
            tableView.window?.makeFirstResponder(tableView)
            tableView.selectAll(nil)
            selectionBinding.wrappedValue = Set(tracks.map(\.id))
            if anchorRow == nil || !(0..<tracks.count).contains(anchorRow!) {
                anchorRow = 0
            }
            return true
        }

        private func handleMouseEvent(_ event: NSEvent) -> NSEvent? {
            guard let tableView else { return event }
            switch event.type {
            case .rightMouseDown:
                guard isTargetEvent(event, in: tableView) else { return event }
                handleContextMouseDown(event, in: tableView)
                return event
            case .leftMouseDown:
                if event.modifierFlags.contains(.control) {
                    guard isTargetEvent(event, in: tableView) else { return event }
                    handleContextMouseDown(event, in: tableView)
                    return event
                }
                if isTracking {
                    stopAutoScroll()
                    marqueeView.hide()
                    isTracking = false
                }
                guard isTargetEvent(event, in: tableView) else { return event }
                let pt = tableView.convert(event.locationInWindow, from: nil)
                let row = tableView.row(at: pt)
                isTracking = true
                didStartDrag = false
                isMarquee = false
                downEvent = event
                downPoint = pt
                lastWindowPoint = event.locationInWindow
                downRow = row
                modifiers = TrackClickModifiers(event.modifierFlags)
                wasRowSelected = row >= 0 && tableView.isRowSelected(row)
                baseIndexes = tableView.selectedRowIndexes
                return nil
            case .leftMouseDragged:
                guard isTracking else { return event }
                lastWindowPoint = event.locationInWindow
                let cur = tableView.convert(event.locationInWindow, from: nil)
                let dx = cur.x - downPoint.x
                let dy = cur.y - downPoint.y
                if !didStartDrag {
                    guard hypot(dx, dy) >= 4 else { return nil }
                    didStartDrag = true
                    let decision = TrackSelectionLogic.decideDrag(
                        wasRowAlreadySelected: wasRowSelected,
                        isInMarginOrBelowRows: downRow < 0,
                        isOnLeadingCoverOrIcon: downPoint.x < 24,
                        modifiers: modifiers,
                        dx: dx,
                        dy: dy
                    )
                    if decision == .dragFiles, downRow >= 0, tracks.indices.contains(downRow) {
                        isTracking = false
                        if !wasRowSelected {
                            anchorRow = downRow
                            let single = IndexSet(integer: downRow)
                            tableView.selectRowIndexes(single, byExtendingSelection: false)
                            syncSelectionBindingFromTable()
                        }
                        let selected = tableView.selectedRowIndexes
                        let dragged = selected.compactMap { tracks.indices.contains($0) ? tracks[$0] : nil }
                        let items = TrackDragBuilder.makeDraggingItems(for: dragged, anchorPoint: downPoint, artworkImage: artworkImage)
                        if !items.isEmpty, let downEvent {
                            tableView.beginDraggingSession(with: items, event: downEvent, source: draggingSource)
                        }
                        downEvent = nil
                        return nil
                    } else {
                        isMarquee = true
                        startAutoScrollTimer()
                    }
                }
                if isMarquee {
                    updateMarquee(in: tableView, to: cur)
                }
                return nil
            case .leftMouseUp:
                guard isTracking else { return event }
                stopAutoScroll()
                marqueeView.hide()
                let wasMarquee = isMarquee
                isTracking = false
                didStartDrag = false
                isMarquee = false
                downEvent = nil
                tableView.window?.makeFirstResponder(tableView)
                if !wasMarquee {
                    if downRow >= 0, tracks.indices.contains(downRow), downRow < tableView.numberOfRows {
                        if event.clickCount >= 2 && modifiers == .none {
                            anchorRow = downRow
                            tableView.selectRowIndexes(IndexSet(integer: downRow), byExtendingSelection: false)
                            syncSelectionBindingFromTable()
                            onPlayIndex?(downRow)
                        } else {
                            let updated = updatedSelectionForClick(row: downRow, in: tableView)
                            tableView.selectRowIndexes(updated, byExtendingSelection: false)
                            syncSelectionBindingFromTable()
                        }
                    } else if modifiers == .none {
                        anchorRow = nil
                        tableView.deselectAll(nil)
                        syncSelectionBindingFromTable()
                    }
                }
                return nil
            default:
                return event
            }
        }

        /// Mirrors the table's row selection into the SwiftUI binding after click/marquee changes.
        private func syncSelectionBindingFromTable() {
            guard let tableView else { return }
            selectionBinding.wrappedValue = TrackSelectionLogic.selectedIDs(in: tracks, rowIndexes: tableView.selectedRowIndexes)
        }

        private func handleContextMouseDown(_ event: NSEvent, in tableView: NSTableView) {
            let pt = tableView.convert(event.locationInWindow, from: nil)
            let row = tableView.row(at: pt)
            if row >= 0, row < tableView.numberOfRows, !tableView.isRowSelected(row) {
                anchorRow = row
                let indexes = IndexSet(integer: row)
                tableView.selectRowIndexes(indexes, byExtendingSelection: false)
                if tracks.indices.contains(row) {
                    selectionBinding.wrappedValue = [tracks[row].id]
                }
            }
        }

        private func updatedSelectionForClick(row: Int, in tableView: NSTableView) -> IndexSet {
            switch modifiers {
            case .none:
                anchorRow = row
                return IndexSet(integer: row)
            case .command:
                var updated = baseIndexes
                if updated.contains(row) {
                    updated.remove(row)
                    if anchorRow == row { anchorRow = updated.first }
                } else {
                    updated.insert(row)
                    anchorRow = row
                }
                return updated
            case .shift:
                let anchor = validAnchorRow(in: tableView) ?? baseIndexes.first ?? 0
                anchorRow = anchor
                return IndexSet(integersIn: min(anchor, row)...max(anchor, row))
            case .commandShift:
                let anchor = validAnchorRow(in: tableView) ?? baseIndexes.first ?? 0
                anchorRow = anchor
                return baseIndexes.union(IndexSet(integersIn: min(anchor, row)...max(anchor, row)))
            }
        }

        private func validAnchorRow(in tableView: NSTableView) -> Int? {
            guard let anchorRow, anchorRow >= 0, anchorRow < tableView.numberOfRows else { return nil }
            return anchorRow
        }

        private func updateMarquee(in tableView: NSTableView, to cur: NSPoint) {
            let minX = max(0, min(tableView.bounds.width, min(downPoint.x, cur.x)))
            let maxX = max(0, min(tableView.bounds.width, max(downPoint.x, cur.x)))
            let minY = max(0, min(tableView.bounds.height, min(downPoint.y, cur.y)))
            let maxY = max(0, min(tableView.bounds.height, max(downPoint.y, cur.y)))
            marqueeView.show(in: NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))

            let range = tableView.rows(in: NSRect(x: 0, y: minY, width: max(1, tableView.bounds.width), height: max(1, maxY - minY)))
            let rowCount = tableView.numberOfRows
            let lo = max(0, range.location)
            let hi = min(rowCount, range.location + range.length)
            let swept = lo < hi ? IndexSet(integersIn: lo..<hi) : IndexSet()

            let target: IndexSet
            switch modifiers {
            case .none:
                target = swept
                if downRow >= 0, downRow < rowCount {
                    anchorRow = downRow
                } else if let first = swept.first {
                    anchorRow = first
                }
            case .shift, .commandShift:
                target = baseIndexes.union(swept)
            case .command:
                target = baseIndexes.symmetricDifference(swept)
            }
            if target != tableView.selectedRowIndexes {
                tableView.selectRowIndexes(target, byExtendingSelection: false)
                syncSelectionBindingFromTable()
            }
        }

        private func startAutoScrollTimer() {
            stopAutoScroll()
            autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.autoScrollTick()
                }
            }
        }

        private func stopAutoScroll() {
            autoScrollTimer?.invalidate()
            autoScrollTimer = nil
        }

        private func autoScrollTick() {
            guard isTracking, isMarquee, let tableView else { return }
            let vis = tableView.visibleRect
            let cur = tableView.convert(lastWindowPoint, from: nil)
            let margin: CGFloat = 32
            var scrolled = false

            if cur.y < vis.minY + margin && vis.minY > 0 {
                let speed = max(2, min(22, (vis.minY + margin - cur.y) * 0.5))
                tableView.scrollToVisible(NSRect(x: 0, y: max(0, vis.minY - speed), width: 1, height: 1))
                scrolled = true
            } else if cur.y > vis.maxY - margin && vis.maxY < tableView.bounds.height {
                let speed = max(2, min(22, (cur.y - (vis.maxY - margin)) * 0.5))
                tableView.scrollToVisible(NSRect(x: 0, y: min(tableView.bounds.height - 1, vis.maxY + speed - 1), width: 1, height: 1))
                scrolled = true
            }

            if scrolled {
                updateMarquee(in: tableView, to: tableView.convert(lastWindowPoint, from: nil))
            }
        }

        private func isTargetEvent(_ event: NSEvent, in tableView: NSTableView) -> Bool {
            guard let window = tableView.window,
                  event.window === window,
                  window.attachedSheet == nil,
                  NSApp.modalWindow == nil,
                  !isNowPlayingVisible() else { return false }
            let root = window.contentView?.superview ?? window.contentView
            guard let hit = root?.hitTest(event.locationInWindow) else { return false }
            guard hit === tableView || hit.isDescendant(of: tableView) else { return false }
            if let header = tableView.headerView, hit === header || hit.isDescendant(of: header) { return false }
            if let scroll = tableView.enclosingScrollView {
                if let vScroller = scroll.verticalScroller, hit === vScroller || hit.isDescendant(of: vScroller) { return false }
                if let hScroller = scroll.horizontalScroller, hit === hScroller || hit.isDescendant(of: hScroller) { return false }
            }
            var ancestor: NSView? = hit
            while let view = ancestor, view !== tableView {
                // SwiftUI menu buttons inside hosting views may not be NSControls; step aside for button-like views too.
                if view is NSControl || String(describing: type(of: view)).lowercased().contains("button") { return false }
                ancestor = view.superview
            }
            return true
        }

        private static func findTable(from anchor: NSView) -> NSTableView? {
            var current: NSView? = anchor
            for _ in 0..<5 {
                guard let view = current, !(view is NSSplitView) else { break }
                if let table = firstMultiColumnTable(in: view) { return table }
                current = view.superview
            }
            return nil
        }

        private static func firstMultiColumnTable(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, !(table is NSOutlineView), table.numberOfColumns > 1 {
                return table
            }
            for subview in view.subviews {
                if let found = firstMultiColumnTable(in: subview) { return found }
            }
            return nil
        }
    }
}
