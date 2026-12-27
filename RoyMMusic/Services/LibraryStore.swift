import Foundation
import Combine
import AVFoundation

struct LocalImportSummary: Sendable {
    let added: Int
    let failures: [String]
}

struct LocalImportOutcome: Sendable {
    let tracks: [Track]
    let failures: [String]
}

enum TrackMetadataError: LocalizedError {
    case emptyTitle
    case duplicateIdentity(String)
    case notFound

    var errorDescription: String? {
        switch self {
        case .emptyTitle:
            return String(localized: "标题不能为空。")
        case .duplicateIdentity(let title):
            return String(localized: "已有歌曲使用「\(title)」这个标题和歌手，请修改后再保存。")
        case .notFound:
            return String(localized: "找不到这首歌，它可能已经被移除。")
        }
    }
}

/// One playlist that contains a duplicated song. `count` is how many copies that
/// playlist holds; values above one are the actionable duplicates.
struct PlaylistDuplicateOccurrence: Identifiable, Sendable {
    let playlistID: String
    let playlistName: String
    let count: Int

    var id: String { playlistID }
    var duplicateCount: Int { max(0, count - 1) }
}

/// A song identity that appears more than once inside a collection, or as both a
/// local file and a completed download. Cross-collection references (for example
/// a song that is both favourited and downloaded) are normal and are not flagged
/// on their own.
struct DuplicateSongGroup: Identifiable, Sendable {
    var identityKey: String
    var title: String
    var artist: String
    var album: String
    var localTracks: [Track]
    var downloadedTracks: [Track]
    var favoriteTracks: [Track]
    var playlistOccurrences: [PlaylistDuplicateOccurrence]

    var id: String { identityKey }
    var localCount: Int { localTracks.count }
    var downloadedCount: Int { downloadedTracks.count }
    var favoriteCount: Int { favoriteTracks.count }
    var playlistDuplicateCount: Int {
        playlistOccurrences.reduce(0) { $0 + $1.duplicateCount }
    }
    var playlistReferenceCount: Int {
        playlistOccurrences.filter { $0.count > 0 }.count
    }
    var hasUnresolvedDownloadDuplicates: Bool { downloadedTracks.count > 1 }

    var duplicateSummary: String {
        var parts: [String] = []
        if localCount > 1 {
            parts.append(String(localized: "本地 \(localCount) 个文件"))
        } else if localCount == 1, downloadedCount > 0 {
            parts.append(String(localized: "本地副本"))
        }
        if downloadedCount > 1 {
            parts.append(String(localized: "下载 \(downloadedCount) 条"))
        }
        if favoriteCount > 1 {
            parts.append(String(localized: "收藏 \(favoriteCount) 条"))
        }
        if playlistDuplicateCount > 0 {
            parts.append(String(localized: "歌单重复 \(playlistDuplicateCount) 条"))
        }
        if playlistReferenceCount > 0 {
            parts.append(String(localized: "\(playlistReferenceCount) 个歌单"))
        }
        return parts.joined(separator: " · ")
    }
}

struct DuplicateMergeReport: Sendable {
    var groupCount: Int = 0
    var changedGroups: Int = 0
    var localRecordsRemoved: Int = 0
    var favoriteDuplicatesRemoved: Int = 0
    var playlistDuplicatesRemoved: Int = 0
    var referencesUpdated: Int = 0
    var archivedFiles: Int = 0
    var archivedBytes: Int64 = 0
    var missingLocalFiles: Int = 0
    var failures: [String] = []

    var hasChanges: Bool {
        localRecordsRemoved > 0
            || favoriteDuplicatesRemoved > 0
            || playlistDuplicatesRemoved > 0
            || referencesUpdated > 0
            || archivedFiles > 0
    }
}

/// One playback event. `history` only keeps the most recent play of each song,
/// so the weekly report keeps a separate capped log with timestamps.
struct PlayLogEntry: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var track: Track
    var playedAt: Date

    init(id: String = UUID().uuidString, track: Track, playedAt: Date = Date()) {
        self.id = id
        self.track = track
        self.playedAt = playedAt
    }
}

/// Locally computed 7-day listening summary. No network access is involved.
struct WeeklyListeningReport: Sendable {
    struct Day: Identifiable, Sendable {
        let date: Date
        let playCount: Int
        let duration: TimeInterval
        var id: Date { date }
    }

    struct Artist: Identifiable, Sendable {
        let name: String
        let playCount: Int
        let duration: TimeInterval
        var id: String { name }
    }

    struct Song: Identifiable, Sendable {
        let track: Track
        let playCount: Int
        let duration: TimeInterval
        var id: String { track.identityKey }
    }

    let startDate: Date
    let endDate: Date
    let playCount: Int
    let uniqueSongCount: Int
    let totalDuration: TimeInterval
    let topArtists: [Artist]
    let topSongs: [Song]
    let days: [Day]

    var isEmpty: Bool { playCount == 0 }
}

struct PlaylistImportResult: Sendable {
    let playlist: Playlist?
    let added: Int
    let duplicates: Int
}

/// User-facing summary of an M3U/JSON import, including entries that were skipped.
struct PlaylistTransferReport: Identifiable, Sendable {
    let id = UUID()
    var title: String = String(localized: "导入结果")
    var importedPlaylists: [String] = []
    var addedTracks: Int = 0
    var duplicateTracks: Int = 0
    var importedLocalFiles: Int = 0
    var restoredFavorites: Int = 0
    var skipped: [String] = []
    var failures: [String] = []

    var hasIssues: Bool { !skipped.isEmpty || !failures.isEmpty }

    mutating func merge(_ other: PlaylistTransferReport) {
        importedPlaylists.append(contentsOf: other.importedPlaylists)
        addedTracks += other.addedTracks
        duplicateTracks += other.duplicateTracks
        importedLocalFiles += other.importedLocalFiles
        restoredFavorites += other.restoredFavorites
        skipped.append(contentsOf: other.skipped)
        failures.append(contentsOf: other.failures)
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var favorites: [Track] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var history: [Track] = []
    @Published private(set) var localTracks: [Track] = []
    @Published private(set) var playLog: [PlayLogEntry] = []
    @Published private(set) var isImporting = false

    /// Local files copied by an in-progress import but not yet attached to a
    /// `localTracks` record. Stale-file cleanup must never remove them.
    private var importingLocalResources: Set<String> = []

    /// Duplicate local files merged out of the library are archived here, under
    /// Documents, so a cleanup can never silently delete the only copy.
    nonisolated static var duplicateArchiveDirectory: URL {
        DiskStore.documentsDirectory.appendingPathComponent("DuplicateBackup", isDirectory: true)
    }

    private struct Snapshot: Codable {
        var favorites: [Track] = []
        var playlists: [Playlist] = []
        var history: [Track] = []
        var localTracks: [Track] = []
        var playLog: [PlayLogEntry] = []

        enum CodingKeys: String, CodingKey {
            case favorites, playlists, history, localTracks, playLog
        }

        init(
            favorites: [Track] = [],
            playlists: [Playlist] = [],
            history: [Track] = [],
            localTracks: [Track] = [],
            playLog: [PlayLogEntry] = []
        ) {
            self.favorites = favorites
            self.playlists = playlists
            self.history = history
            self.localTracks = localTracks
            self.playLog = playLog
        }

        /// Older `library.json` files have no `playLog`; decode it optionally so
        /// existing libraries keep loading after the report feature is added.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            favorites = try container.decodeIfPresent([Track].self, forKey: .favorites) ?? []
            playlists = try container.decodeIfPresent([Playlist].self, forKey: .playlists) ?? []
            history = try container.decodeIfPresent([Track].self, forKey: .history) ?? []
            localTracks = try container.decodeIfPresent([Track].self, forKey: .localTracks) ?? []
            // A damaged report log must never prevent the rest of the library
            // from loading.
            playLog = (try? container.decodeIfPresent([PlayLogEntry].self, forKey: .playLog)) ?? []
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(favorites, forKey: .favorites)
            try container.encode(playlists, forKey: .playlists)
            try container.encode(history, forKey: .history)
            try container.encode(localTracks, forKey: .localTracks)
            try container.encode(playLog, forKey: .playLog)
        }
    }

    init() {
        if let snapshot = DiskStore.load(Snapshot.self, from: "library.json") {
            favorites = snapshot.favorites
            playlists = snapshot.playlists
            history = snapshot.history
            localTracks = snapshot.localTracks
            playLog = snapshot.playLog
        }
    }

    private func persist() {
        DiskStore.save(
            Snapshot(
                favorites: favorites,
                playlists: playlists,
                history: history,
                localTracks: localTracks,
                playLog: playLog
            ),
            to: "library.json"
        )
    }

    // MARK: - Favorites

    func isFavorite(_ track: Track) -> Bool {
        favorites.contains { $0.identityKey == track.identityKey }
    }

    func toggleFavorite(_ track: Track) {
        if let index = favorites.firstIndex(where: { $0.identityKey == track.identityKey }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(track, at: 0)
        }
        persist()
    }

    // MARK: - History

    func recordPlayed(_ track: Track) {
        history.removeAll { $0.identityKey == track.identityKey }
        history.insert(track, at: 0)
        if history.count > 60 {
            history.removeLast(history.count - 60)
        }
        playLog.append(PlayLogEntry(track: reportTrack(from: track)))
        // The report only needs seven days, so keep a small recent window rather
        // than growing `library.json` indefinitely.
        let cutoff = Calendar.current.date(byAdding: .day, value: -8, to: Date()) ?? Date()
        playLog.removeAll { $0.playedAt < cutoff }
        if playLog.count > 500 {
            playLog.removeFirst(playLog.count - 500)
        }
        persist()
    }

    /// The report only needs display metadata, so keep bulky candidate lists and
    /// LX payloads out of the persisted play log.
    private func reportTrack(from track: Track) -> Track {
        Track(
            id: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration,
            coverURL: track.coverURL,
            coverAssetName: track.coverAssetName,
            localCoverFile: track.localCoverFile,
            kind: track.kind,
            sourceID: track.sourceID,
            remoteID: track.remoteID,
            resource: track.resource,
            qualities: [],
            alternates: [],
            lx: nil
        )
    }

    func clearHistory() {
        history = []
        playLog = []
        persist()
    }

    // MARK: - Playlists

    func playlist(withID id: String) -> Playlist? {
        playlists.first { $0.id == id }
    }

    @discardableResult
    func createPlaylist(named name: String, note: String = "") -> Playlist? {
        let trimmed = name.lxTrimmed
        guard !trimmed.isEmpty else { return nil }
        let playlist = Playlist(name: trimmed, note: note.lxTrimmed)
        playlists.insert(playlist, at: 0)
        persist()
        return playlist
    }

    @discardableResult
    func renamePlaylist(id: String, to name: String) -> Bool {
        let trimmed = name.lxTrimmed
        guard !trimmed.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }) else {
            return false
        }
        playlists[index].name = trimmed
        playlists[index].updatedAt = Date()
        persist()
        return true
    }

    func deletePlaylist(id: String) {
        playlists.removeAll { $0.id == id }
        persist()
    }

    func playlistContains(_ track: Track, playlistID: String) -> Bool {
        guard let playlist = playlist(withID: playlistID) else { return false }
        return playlist.tracks.contains { $0.identityKey == track.identityKey }
    }

    @discardableResult
    func add(_ track: Track, toPlaylist playlistID: String) -> Bool {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return false }
        if let existingIndex = playlists[index].tracks.firstIndex(where: { $0.identityKey == track.identityKey }) {
            mergeCandidates(into: &playlists[index].tracks[existingIndex], from: track)
            playlists[index].updatedAt = Date()
            persist()
            return false
        }
        playlists[index].tracks.append(track)
        playlists[index].updatedAt = Date()
        persist()
        return true
    }

    func remove(_ track: Track, fromPlaylist playlistID: String) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].tracks.removeAll { $0.identityKey == track.identityKey }
        playlists[index].updatedAt = Date()
        persist()
    }

    @discardableResult
    func toggle(_ track: Track, inPlaylist playlistID: String) -> Bool {
        if playlistContains(track, playlistID: playlistID) {
            remove(track, fromPlaylist: playlistID)
            return false
        }
        return add(track, toPlaylist: playlistID)
    }

    /// Merges alternates and richer quality metadata when the same song is saved twice.
    private func mergeCandidates(into existing: inout Track, from incoming: Track) {
        guard existing.kind == .remote else { return }
        if existing.qualities.count < incoming.qualities.count {
            existing.qualities = incoming.qualities
        }
        for candidate in incoming.allCandidates {
            if candidate.id == existing.primaryCandidate?.id {
                if let cover = existing.coverURL, !cover.isEmpty {
                    // keep the existing cover; both point at the same song
                } else {
                    existing.coverURL = candidate.coverURL
                }
            } else {
                existing.merge(candidate: candidate)
            }
        }
    }

    // MARK: - Local music

    func importLocal(urls: [URL]) async -> LocalImportSummary {
        let outcome = await importLocalTracks(urls: urls)
        return LocalImportSummary(added: outcome.tracks.count, failures: outcome.failures)
    }

    /// Imports audio files and also returns the created tracks so playlist
    /// importers can add them to an imported playlist.
    func importLocalTracks(urls: [URL]) async -> LocalImportOutcome {
        guard !urls.isEmpty else { return LocalImportOutcome(tracks: [], failures: []) }
        isImporting = true
        defer { isImporting = false }

        var imported: [Track] = []
        var failures: [String] = []
        var copiedResources = Set<String>()
        defer { importingLocalResources.subtract(copiedResources) }

        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }

            do {
                let ext = url.pathExtension.isEmpty ? "audio" : url.pathExtension.lowercased()
                let fileName = "\(UUID().uuidString).\(ext)"
                let destination = DiskStore.localMusicDirectory.appendingPathComponent(fileName)
                try FileManager.default.copyItem(at: url, to: destination)
                copiedResources.insert(fileName)
                importingLocalResources.insert(fileName)

                let asset = AVURLAsset(url: destination)
                let loadedDuration = try? await asset.load(.duration)
                let metadata = try? await asset.load(.commonMetadata)

                var title = ""
                var artist = ""
                var album = ""
                if let metadata {
                    title = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierTitle)
                        .first?.stringValue?.lxTrimmed ?? ""
                    artist = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtist)
                        .first?.stringValue?.lxTrimmed ?? ""
                    album = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierAlbumName)
                        .first?.stringValue?.lxTrimmed ?? ""
                }
                if title.isEmpty {
                    title = url.deletingPathExtension().lastPathComponent
                }
                if artist.isEmpty { artist = String(localized: "本地文件") }
                let duration: TimeInterval? = {
                    guard let value = loadedDuration?.seconds, value.isFinite, value > 0 else { return nil }
                    return value
                }()

                let track = Track(
                    id: "local::\(fileName)",
                    title: title,
                    artist: artist,
                    album: album.isEmpty ? String(localized: "本地音乐") : album,
                    duration: duration,
                    coverURL: nil,
                    coverAssetName: nil,
                    kind: .local,
                    sourceID: "local",
                    remoteID: nil,
                    resource: fileName,
                    qualities: [],
                    alternates: []
                )
                imported.append(track)
            } catch {
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }

        if !imported.isEmpty {
            localTracks.insert(contentsOf: imported, at: 0)
            persist()
        }
        return LocalImportOutcome(tracks: imported, failures: failures)
    }

    func deleteLocalTrack(_ track: Track) {
        if let resource = track.resource {
            DiskStore.removeFile(at: DiskStore.localMusicDirectory.appendingPathComponent(resource))
        }
        localTracks.removeAll { $0.id == track.id }
        let key = track.identityKey
        favorites.removeAll { $0.identityKey == key }
        history.removeAll { $0.identityKey == key }
        playLog.removeAll { $0.track.identityKey == key }
        for index in playlists.indices {
            playlists[index].tracks.removeAll { $0.identityKey == key }
        }
        persist()
    }

    /// Deletes every imported local audio file and removes its references from
    /// favourites, history and playlists. Downloaded music and online favourites
    /// are not touched.
    func deleteAllLocalTracks() {
        let tracks = localTracks
        for track in tracks {
            if let resource = track.resource, !resource.isEmpty {
                DiskStore.removeFile(at: DiskStore.localMusicDirectory.appendingPathComponent(resource))
            }
        }
        let keys = Set(tracks.map(\.identityKey))
        localTracks = []
        favorites.removeAll { keys.contains($0.identityKey) }
        history.removeAll { keys.contains($0.identityKey) }
        playLog.removeAll { keys.contains($0.track.identityKey) }
        for index in playlists.indices {
            playlists[index].tracks.removeAll { keys.contains($0.identityKey) }
        }
        persist()
    }

    // MARK: - Local metadata editing

    /// True when a title+artist identity is already used by a local file, a
    /// favourite or a playlist. History is deliberately ignored because it is
    /// only a recency list. `excludingOldKey` permits edits that keep the identity.
    func hasIdentityConflict(_ identityKey: String, excludingOldKey: String? = nil) -> Bool {
        if let excludingOldKey, identityKey == excludingOldKey { return false }
        if localTracks.contains(where: { $0.identityKey == identityKey }) { return true }
        if favorites.contains(where: { $0.identityKey == identityKey }) { return true }
        if playlists.contains(where: { playlist in
            playlist.tracks.contains { $0.identityKey == identityKey }
        }) {
            return true
        }
        return false
    }

    /// Edits metadata for a local track while preserving its file and id. The
    /// title is required; an empty artist falls back to "未知歌手" so the song
    /// always has a stable identity. Favourite, history, weekly-report and
    /// playlist references are updated (their existing kind/resource/candidate
    /// data is kept, only title/artist/album change).
    @discardableResult
    func updateLocalTrackMetadata(
        _ track: Track,
        title: String,
        artist: String,
        album: String
    ) throws -> Track {
        let trimmedTitle = title.lxTrimmed
        guard !trimmedTitle.isEmpty else { throw TrackMetadataError.emptyTitle }
        let trimmedArtist = artist.lxTrimmed.isEmpty ? String(localized: "未知歌手") : artist.lxTrimmed
        let trimmedAlbum = album.lxTrimmed

        guard let index = localTracks.firstIndex(where: { $0.id == track.id }) else {
            throw TrackMetadataError.notFound
        }
        let oldKey = localTracks[index].identityKey
        let newKey = Track.identityKey(title: trimmedTitle, artist: trimmedArtist)
        if newKey != oldKey, hasIdentityConflict(newKey, excludingOldKey: oldKey) {
            throw TrackMetadataError.duplicateIdentity(trimmedTitle)
        }

        var updated = localTracks[index]
        updated.title = trimmedTitle
        updated.artist = trimmedArtist
        updated.album = trimmedAlbum
        localTracks[index] = updated
        rewriteReferences(from: oldKey, to: updated)
        persist()
        return updated
    }

    /// Propagates a downloaded track's metadata change to favourite, history and
    /// playlist references. The caller validates identity collisions first.
    @discardableResult
    func updateReferencesAfterMetadataChange(from oldKey: String, to updated: Track) -> Int {
        let changed = rewriteReferences(from: oldKey, to: updated)
        if changed > 0 {
            persist()
        }
        return changed
    }

    @discardableResult
    private func rewriteReferences(from oldKey: String, to updated: Track) -> Int {
        var changed = 0
        func rewrite(_ track: Track) -> Track {
            guard track.identityKey == oldKey else { return track }
            changed += 1
            return metadataApplied(updated, to: track)
        }

        favorites = favorites.map(rewrite)
        for index in playlists.indices {
            playlists[index].tracks = playlists[index].tracks.map(rewrite)
            if playlists[index].tracks.contains(where: { $0.identityKey == updated.identityKey }) {
                playlists[index].updatedAt = Date()
            }
        }
        history = deduplicated(history.map(rewrite))
        playLog = playLog.map { entry in
            var updatedEntry = entry
            updatedEntry.track = rewrite(entry.track)
            return updatedEntry
        }
        return changed
    }

    /// Copies display metadata only, preserving kind, resource and candidate
    /// lists. This is what keeps remote alternates and local file references
    /// intact while a song's title/artist/album changes.
    private func metadataApplied(_ metadata: Track, to track: Track) -> Track {
        var result = track
        result.title = metadata.title
        result.artist = metadata.artist
        result.album = metadata.album
        return result
    }

    private func deduplicated(_ tracks: [Track]) -> [Track] {
        var result: [Track] = []
        var indexByKey: [String: Int] = [:]
        for track in tracks {
            if let index = indexByKey[track.identityKey] {
                mergeCandidates(into: &result[index], from: track)
            } else {
                indexByKey[track.identityKey] = result.count
                result.append(track)
            }
        }
        return result
    }

    // MARK: - Duplicate cleanup

    /// Finds duplicate songs by identity (folded title + artist) inside local
    /// music, downloads, favourites and individual playlists, as well as local
    /// files that duplicate a completed download. References across different
    /// collections are normal and are not flagged on their own.
    func duplicateSongGroups(downloadedTracks: [Track] = []) -> [DuplicateSongGroup] {
        var duplicateKeys = Set<String>()
        func collect(_ tracks: [Track]) {
            var counts: [String: Int] = [:]
            for track in tracks {
                counts[track.identityKey, default: 0] += 1
            }
            for (key, count) in counts where count > 1 {
                duplicateKeys.insert(key)
            }
        }

        collect(localTracks)
        collect(downloadedTracks)
        collect(favorites)
        for playlist in playlists {
            var counts: [String: Int] = [:]
            for track in playlist.tracks {
                counts[track.identityKey, default: 0] += 1
            }
            for (key, count) in counts where count > 1 {
                duplicateKeys.insert(key)
            }
        }

        let localKeys = Set(localTracks.map(\.identityKey))
        let downloadKeys = Set(downloadedTracks.map(\.identityKey))
        duplicateKeys.formUnion(localKeys.intersection(downloadKeys))
        guard !duplicateKeys.isEmpty else { return [] }

        let allTracks = localTracks + downloadedTracks + favorites + playlists.flatMap { $0.tracks }
        var firstIndex: [String: Int] = [:]
        for (index, track) in allTracks.enumerated() where firstIndex[track.identityKey] == nil {
            firstIndex[track.identityKey] = index
        }
        let orderedKeys = duplicateKeys.sorted { left, right in
            (firstIndex[left] ?? Int.max) < (firstIndex[right] ?? Int.max)
        }

        return orderedKeys.map { key in
            let local = localTracks.filter { $0.identityKey == key }
            let downloaded = downloadedTracks.filter { $0.identityKey == key }
            let favorite = favorites.filter { $0.identityKey == key }
            let playlistOccurrences = playlists.compactMap { playlist -> PlaylistDuplicateOccurrence? in
                let count = playlist.tracks.filter { $0.identityKey == key }.count
                guard count > 0 else { return nil }
                return PlaylistDuplicateOccurrence(
                    playlistID: playlist.id,
                    playlistName: playlist.name,
                    count: count
                )
            }
            let canonical = downloaded.first
                ?? local.first
                ?? favorite.first
                ?? firstPlaylistTrack(for: key)
            return DuplicateSongGroup(
                identityKey: key,
                title: canonical?.title ?? String(localized: "未知歌曲"),
                artist: canonical?.artist ?? String(localized: "未知歌手"),
                album: canonical?.album ?? "",
                localTracks: local,
                downloadedTracks: downloaded,
                favoriteTracks: favorite,
                playlistOccurrences: playlistOccurrences
            )
        }
    }

    /// Safely merges duplicate groups.
    ///
    /// - The library keeps one canonical metadata record per identity.
    /// - Extra local files are **moved** (never deleted) to
    ///   `Documents/RoyMMusic/DuplicateBackup`; if a move fails its record is
    ///   left untouched.
    /// - Downloads are owned by `DownloadManager` and are never removed here.
    ///   A local file duplicating a download is archived, with the download
    ///   becoming the canonical track.
    /// - Favourites, playlists, history and the weekly-report log are rewritten
    ///   to the canonical metadata. Existing remote candidates on those
    ///   references are preserved because only title/artist/album are changed.
    @discardableResult
    func mergeDuplicateSongs(
        downloadedTracks: [Track] = [],
        archiveDirectory: URL = LibraryStore.duplicateArchiveDirectory
    ) -> DuplicateMergeReport {
        let groups = duplicateSongGroups(downloadedTracks: downloadedTracks)
        var report = DuplicateMergeReport(groupCount: groups.count)
        guard !groups.isEmpty else { return report }

        try? FileManager.default.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)

        var removedLocalIDs = Set<String>()
        var canonicalByKey: [String: Track] = [:]
        var keptLocalResourceByKey: [String: String] = [:]
        var mutatedKeys = Set<String>()

        for group in groups {
            let key = group.identityKey
            let keepLocal: Track?
            if group.downloadedTracks.isEmpty {
                keepLocal = group.localTracks.first(where: { track in
                    guard let resource = track.resource, !resource.isEmpty else { return false }
                    return FileManager.default.fileExists(
                        atPath: DiskStore.localMusicDirectory.appendingPathComponent(resource).path
                    )
                }) ?? group.localTracks.first
            } else {
                keepLocal = nil
            }
            guard let canonical = keepLocal
                ?? group.downloadedTracks.first
                ?? group.favoriteTracks.first
                ?? firstPlaylistTrack(for: key) else {
                continue
            }
            canonicalByKey[key] = canonical
            if let resource = keepLocal?.resource, !resource.isEmpty {
                keptLocalResourceByKey[key] = resource
            }

            for track in group.localTracks where track.id != keepLocal?.id {
                guard let resource = track.resource, !resource.isEmpty else {
                    removedLocalIDs.insert(track.id)
                    report.localRecordsRemoved += 1
                    mutatedKeys.insert(key)
                    continue
                }
                let source = DiskStore.localMusicDirectory.appendingPathComponent(resource)
                if FileManager.default.fileExists(atPath: source.path) {
                    let size = StorageMaintenance.fileSize(at: source)
                    let archiveName = "\(UUID().uuidString)_\(resource)"
                    let destination = archiveDirectory.appendingPathComponent(archiveName)
                    do {
                        try FileManager.default.moveItem(at: source, to: destination)
                        report.archivedFiles += 1
                        report.archivedBytes += size
                        removedLocalIDs.insert(track.id)
                        report.localRecordsRemoved += 1
                        mutatedKeys.insert(key)
                    } catch {
                        // Keep the record when the file could not be moved, so no
                        // reference is left pointing at a missing/reserved path.
                        report.failures.append(String(localized: "无法归档本地文件 \(resource)：\(error.localizedDescription)"))
                        continue
                    }
                } else {
                    report.missingLocalFiles += 1
                    removedLocalIDs.insert(track.id)
                    report.localRecordsRemoved += 1
                    mutatedKeys.insert(key)
                }
            }
        }

        if !removedLocalIDs.isEmpty {
            localTracks.removeAll { removedLocalIDs.contains($0.id) }
        }

        var referenceChanges = 0
        func rewriteForMerge(_ track: Track) -> Track {
            guard let canonical = canonicalByKey[track.identityKey] else { return track }
            if track.kind == .local {
                if let keptResource = keptLocalResourceByKey[track.identityKey] {
                    if track.resource == keptResource {
                        let updated = metadataApplied(canonical, to: track)
                        if updated != track {
                            referenceChanges += 1
                            mutatedKeys.insert(track.identityKey)
                        }
                        return updated
                    }
                    referenceChanges += 1
                    mutatedKeys.insert(track.identityKey)
                    return canonical
                }
                referenceChanges += 1
                mutatedKeys.insert(track.identityKey)
                return canonical
            }
            let updated = metadataApplied(canonical, to: track)
            if updated != track {
                referenceChanges += 1
                mutatedKeys.insert(track.identityKey)
            }
            return updated
        }

        if !favorites.isEmpty {
            var newFavorites: [Track] = []
            var indexByKey: [String: Int] = [:]
            for track in favorites {
                let rewritten = rewriteForMerge(track)
                if let index = indexByKey[rewritten.identityKey] {
                    mergeCandidates(into: &newFavorites[index], from: rewritten)
                    report.favoriteDuplicatesRemoved += 1
                    mutatedKeys.insert(rewritten.identityKey)
                } else {
                    indexByKey[rewritten.identityKey] = newFavorites.count
                    newFavorites.append(rewritten)
                }
            }
            favorites = newFavorites
        }

        for playlistIndex in playlists.indices {
            let original = playlists[playlistIndex].tracks
            var newTracks: [Track] = []
            var indexByKey: [String: Int] = [:]
            var removed = 0
            var changed = false
            for track in original {
                let rewritten = rewriteForMerge(track)
                if let index = indexByKey[rewritten.identityKey] {
                    mergeCandidates(into: &newTracks[index], from: rewritten)
                    removed += 1
                    mutatedKeys.insert(rewritten.identityKey)
                } else {
                    indexByKey[rewritten.identityKey] = newTracks.count
                    newTracks.append(rewritten)
                }
                if rewritten != track { changed = true }
            }
            if changed || removed > 0 {
                playlists[playlistIndex].tracks = newTracks
                playlists[playlistIndex].updatedAt = Date()
                report.playlistDuplicatesRemoved += removed
            }
        }

        if !history.isEmpty {
            var newHistory: [Track] = []
            var seen = Set<String>()
            for track in history {
                let rewritten = rewriteForMerge(track)
                guard seen.insert(rewritten.identityKey).inserted else { continue }
                newHistory.append(rewritten)
            }
            history = newHistory
        }

        for index in playLog.indices {
            let rewritten = rewriteForMerge(playLog[index].track)
            if rewritten != playLog[index].track {
                playLog[index].track = rewritten
            }
        }

        report.referencesUpdated = referenceChanges
        report.changedGroups = mutatedKeys.count
        if !mutatedKeys.isEmpty {
            persist()
        }
        return report
    }

    private func firstPlaylistTrack(for identityKey: String) -> Track? {
        for playlist in playlists {
            if let track = playlist.tracks.first(where: { $0.identityKey == identityKey }) {
                return track
            }
        }
        return nil
    }

    // MARK: - Storage cleanup

    /// Every resource/cover filename referenced anywhere in the library. Used
    /// by stale-file cleanup so files that are still reachable from favourites,
    /// playlists or history are never removed.
    var allReferencedFileNames: Set<String> {
        var names = Set<String>()
        func add(_ track: Track) {
            if let resource = track.resource, !resource.isEmpty {
                names.insert(resource)
            }
            if let cover = track.localCoverFile, !cover.isEmpty {
                names.insert(cover)
            }
        }
        localTracks.forEach(add)
        favorites.forEach(add)
        playlists.forEach { playlist in playlist.tracks.forEach(add) }
        history.forEach(add)
        playLog.forEach { entry in add(entry.track) }
        return names
    }

    func cleanupPreview(referencedFileNames: Set<String> = []) -> StorageCleanupSummary {
        var keep = allReferencedFileNames
        keep.formUnion(referencedFileNames)
        keep.formUnion(importingLocalResources)
        return StorageMaintenance.cleanupPreview(
            in: DiskStore.localMusicDirectory,
            keeping: keep
        )
    }

    @discardableResult
    func cleanupStaleLocalFiles(referencedFileNames: Set<String> = []) -> StorageCleanupSummary {
        var keep = allReferencedFileNames
        keep.formUnion(referencedFileNames)
        keep.formUnion(importingLocalResources)
        return StorageMaintenance.cleanupStaleFiles(
            in: DiskStore.localMusicDirectory,
            keeping: keep
        )
    }

    // MARK: - Weekly listening report

    /// Aggregates the local play log for the last seven calendar days. Listening
    /// time is the sum of played track durations (available metadata) rather than
    /// measured wall-clock playback time.
    func weeklyListeningReport(
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> WeeklyListeningReport {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let entries = playLog.filter { $0.playedAt >= start && $0.playedAt <= now }

        var dayBuckets: [Date: (count: Int, duration: TimeInterval)] = [:]
        for entry in entries {
            let day = calendar.startOfDay(for: entry.playedAt)
            var bucket = dayBuckets[day] ?? (0, 0)
            bucket.count += 1
            bucket.duration += weeklyDuration(of: entry.track)
            dayBuckets[day] = bucket
        }
        let days: [WeeklyListeningReport.Day] = (0..<7).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            let bucket = dayBuckets[calendar.startOfDay(for: date)] ?? (0, 0)
            return WeeklyListeningReport.Day(date: date, playCount: bucket.count, duration: bucket.duration)
        }

        var songIndex: [String: Int] = [:]
        var songs: [WeeklyListeningReport.Song] = []
        var artistIndex: [String: Int] = [:]
        var artists: [WeeklyListeningReport.Artist] = []
        var totalDuration: TimeInterval = 0

        for entry in entries {
            let track = entry.track
            let duration = weeklyDuration(of: track)
            totalDuration += duration

            if let index = songIndex[track.identityKey] {
                let current = songs[index]
                songs[index] = WeeklyListeningReport.Song(
                    track: current.track,
                    playCount: current.playCount + 1,
                    duration: current.duration + duration
                )
            } else {
                songIndex[track.identityKey] = songs.count
                songs.append(WeeklyListeningReport.Song(track: track, playCount: 1, duration: duration))
            }

            let trimmedArtist = track.artist.lxTrimmed
            let artistName = trimmedArtist.isEmpty ? String(localized: "未知歌手") : trimmedArtist
            let artistKey = artistName.lxFolded
            if let index = artistIndex[artistKey] {
                let current = artists[index]
                artists[index] = WeeklyListeningReport.Artist(
                    name: current.name,
                    playCount: current.playCount + 1,
                    duration: current.duration + duration
                )
            } else {
                artistIndex[artistKey] = artists.count
                artists.append(WeeklyListeningReport.Artist(name: artistName, playCount: 1, duration: duration))
            }
        }

        songs.sort {
            if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
            if $0.duration != $1.duration { return $0.duration > $1.duration }
            return $0.track.title.lxFolded < $1.track.title.lxFolded
        }
        artists.sort {
            if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
            if $0.duration != $1.duration { return $0.duration > $1.duration }
            return $0.name.lxFolded < $1.name.lxFolded
        }

        return WeeklyListeningReport(
            startDate: start,
            endDate: now,
            playCount: entries.count,
            uniqueSongCount: songs.count,
            totalDuration: totalDuration,
            topArtists: Array(artists.prefix(5)),
            topSongs: Array(songs.prefix(5)),
            days: days
        )
    }

    private func weeklyDuration(of track: Track) -> TimeInterval {
        guard let duration = track.duration, duration.isFinite, duration > 0 else { return 0 }
        // Clamp implausible metadata so a broken source cannot overflow the
        // report's time formatting.
        return min(duration, 86_400)
    }

    // MARK: - Imported playlists and files

    /// Restores a full playlist (used by JSON import). When the saved id already
    /// exists a copy with a fresh id and a unique name is created instead of
    /// overwriting the existing playlist.
    @discardableResult
    func importPlaylist(_ imported: Playlist) -> PlaylistImportResult {
        var playlist = imported
        let trimmedName = playlist.name.lxTrimmed
        playlist.name = trimmedName.isEmpty ? String(localized: "导入的歌单") : trimmedName
        if playlists.contains(where: { $0.id == playlist.id }) {
            playlist.id = UUID().uuidString
            playlist.name = uniquePlaylistName(playlist.name)
            playlist.createdAt = Date()
        }

        var deduped: [Track] = []
        var indexByKey: [String: Int] = [:]
        var duplicates = 0
        for track in playlist.tracks {
            if let index = indexByKey[track.identityKey] {
                mergeCandidates(into: &deduped[index], from: track)
                duplicates += 1
            } else {
                indexByKey[track.identityKey] = deduped.count
                deduped.append(track)
            }
        }
        playlist.tracks = deduped
        playlist.updatedAt = Date()
        playlists.insert(playlist, at: 0)
        persist()
        return PlaylistImportResult(playlist: playlist, added: deduped.count, duplicates: duplicates)
    }

    /// Creates a new playlist from resolved tracks. Names are made unique so a
    /// repeated import never silently replaces an existing playlist.
    @discardableResult
    func addImportedTracks(_ tracks: [Track], playlistName: String, note: String = "") -> PlaylistImportResult {
        let created = Playlist(name: uniquePlaylistName(playlistName), note: note.lxTrimmed)
        playlists.insert(created, at: 0)
        var added = 0
        var duplicates = 0
        for track in tracks {
            if add(track, toPlaylist: created.id) {
                added += 1
            } else {
                duplicates += 1
            }
        }
        persist()
        return PlaylistImportResult(
            playlist: playlist(withID: created.id),
            added: added,
            duplicates: duplicates
        )
    }

    private func uniquePlaylistName(_ requested: String) -> String {
        let trimmed = requested.lxTrimmed
        let root = trimmed.isEmpty ? String(localized: "导入的歌单") : trimmed
        if !playlists.contains(where: { $0.name.lxFolded == root.lxFolded }) {
            return root
        }
        var index = 2
        while playlists.contains(where: { $0.name.lxFolded == "\(root)（\(index)）".lxFolded }) {
            index += 1
        }
        return "\(root)（\(index)）"
    }

    /// Imports a playlist JSON produced by this app, or a compatible `Playlist`,
    /// `[Playlist]`, `[Track]` or library-snapshot JSON. Malformed input is
    /// reported in the result instead of throwing.
    func importJSONFile(data: Data, fileName: String) -> PlaylistTransferReport {
        var report = PlaylistTransferReport(title: String(localized: "导入结果"))
        guard let payload = PlaylistTransferCodec.decodeJSON(data) else {
            report.failures.append(String(localized: "\(fileName)：无法识别该 JSON 文件，未导入任何内容。"))
            return report
        }

        for playlist in payload.playlists {
            let result = importPlaylist(playlist)
            if let stored = result.playlist {
                report.importedPlaylists.append(stored.name)
            }
            report.addedTracks += result.added
            report.duplicateTracks += result.duplicates
        }

        if !payload.tracks.isEmpty {
            let baseName = (fileName as NSString).deletingPathExtension
            let result = addImportedTracks(payload.tracks, playlistName: baseName, note: String(localized: "从 \(fileName) 导入"))
            if let stored = result.playlist {
                report.importedPlaylists.append(stored.name)
            }
            report.addedTracks += result.added
            report.duplicateTracks += result.duplicates
        }

        if !payload.favorites.isEmpty {
            var restored = 0
            for track in payload.favorites where !favorites.contains(where: { $0.identityKey == track.identityKey }) {
                favorites.insert(track, at: 0)
                restored += 1
            }
            if restored > 0 {
                persist()
            }
            report.restoredFavorites = restored
        }

        if report.importedPlaylists.isEmpty, report.addedTracks == 0, report.restoredFavorites == 0 {
            report.failures.append(String(localized: "\(fileName)：文件里没有可导入的歌单、歌曲或收藏。"))
        }
        return report
    }

    /// Imports an M3U/M3U8 playlist. Local file entries go through
    /// `importLocalTracks`; entries tagged with `#ROYMTRACK` restore the exact
    /// track (including remote candidates) when a playable source exists.
    /// Everything that cannot be resolved is listed in `report.skipped`.
    func importM3UFile(
        data: Data,
        fileName: String,
        baseDirectory: URL?,
        registry: SourceRegistry,
        knownTracksByPath: [String: Track] = [:]
    ) async -> PlaylistTransferReport {
        var report = PlaylistTransferReport(title: String(localized: "导入结果"))
        let decoded = PlaylistTransferCodec.decodeM3U(data)
        guard !decoded.entries.isEmpty else {
            report.failures.append(String(localized: "\(fileName)：没有找到可导入的歌曲条目。"))
            return report
        }

        var tracks: [Track] = []
        var resolvedByPath: [String: Track] = [:]

        for (offset, entry) in decoded.entries.enumerated() {
            let label = entry.label(fallbackIndex: offset + 1)

            if let location = entry.location,
               let fileURL = PlaylistTransferCodec.localFileURL(from: location, baseDirectory: baseDirectory) {
                let path = fileURL.standardizedFileURL.path
                if let known = resolvedByPath[path] ?? knownTracksByPath[path] {
                    tracks.append(known)
                    continue
                }
                guard FileManager.default.fileExists(atPath: path) else {
                    report.skipped.append(String(localized: "\(label)：本地文件不存在（\(fileURL.lastPathComponent)）"))
                    continue
                }
                let outcome = await importLocalTracks(urls: [fileURL])
                if let imported = outcome.tracks.first {
                    resolvedByPath[path] = imported
                    tracks.append(imported)
                    report.importedLocalFiles += 1
                } else {
                    let reason = outcome.failures.first ?? String(localized: "无法读取该文件")
                    report.skipped.append("\(label)：\(reason)")
                }
                continue
            }

            if let encoded = entry.encodedTrack {
                if let restored = restorableTrack(encoded, registry: registry) {
                    tracks.append(restored)
                } else {
                    report.skipped.append(String(localized: "\(label)：音源不可用或文件缺失，无法恢复"))
                }
                continue
            }

            if let location = entry.location, let url = URL(string: location) {
                if let remote = PlaylistTransferCodec.remoteTrack(from: url) {
                    if isRemoteTrackPlayable(remote, registry: registry) {
                        tracks.append(remote)
                    } else {
                        report.skipped.append(String(localized: "\(label)：远程条目来自未启用的音源，已跳过"))
                    }
                    continue
                }
                if let demo = PlaylistTransferCodec.demoTrack(from: url) {
                    tracks.append(demo)
                    continue
                }
            }

            if let location = entry.location {
                let lowered = location.lowercased()
                if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
                    report.skipped.append(String(localized: "\(label)：远程链接无法直接解析为应用音源，已跳过"))
                } else {
                    report.skipped.append(String(localized: "\(label)：不支持的条目「\(location)」"))
                }
            } else {
                report.skipped.append(String(localized: "\(label)：缺少可播放的位置"))
            }
        }

        guard !tracks.isEmpty else {
            report.failures.append(String(localized: "\(fileName)：没有可导入的歌曲，未创建歌单。"))
            return report
        }

        let baseName = (fileName as NSString).deletingPathExtension
        let requestedName = decoded.name?.lxTrimmed ?? ""
        let result = addImportedTracks(
            tracks,
            playlistName: requestedName.isEmpty ? baseName : requestedName,
            note: String(localized: "从 \(fileName) 导入")
        )
        if let stored = result.playlist {
            report.importedPlaylists.append(stored.name)
        }
        report.addedTracks += result.added
        report.duplicateTracks += result.duplicates
        return report
    }

    private func isRemoteTrackPlayable(_ track: Track, registry: SourceRegistry) -> Bool {
        track.allCandidates.contains { candidate in
            let sourceID = candidate.sourceID
            if registry.source(withID: sourceID) != nil {
                return registry.isEnabled(sourceID)
            }
            if let platform = LXPlatform.fromSourceID(sourceID) {
                return registry.lxSources?.availablePlatforms.contains(platform) ?? false
            }
            if let scriptID = MusicFreeSourceRecord.scriptID(fromRegistrySourceID: sourceID) {
                return registry.musicFreeSources?.isAvailable(scriptID: scriptID) ?? false
            }
            return false
        }
    }

    private func restorableTrack(_ track: Track, registry: SourceRegistry) -> Track? {
        switch track.kind {
        case .remote:
            return isRemoteTrackPlayable(track, registry: registry) ? track : nil
        case .demo:
            guard let resource = track.resource,
                  Bundle.main.url(forResource: resource, withExtension: "mp3") != nil else {
                return nil
            }
            return track
        case .local:
            guard let resource = track.resource else { return nil }
            let url = DiskStore.localMusicDirectory.appendingPathComponent(resource)
            return FileManager.default.fileExists(atPath: url.path) ? track : nil
        case .downloaded:
            guard let resource = track.resource else { return nil }
            let url = DiskStore.downloadsDirectory.appendingPathComponent(resource)
            return FileManager.default.fileExists(atPath: url.path) ? track : nil
        }
    }

    // MARK: - Reset and maintenance

    func reset() {
        favorites = []
        playlists = []
        history = []
        localTracks = []
        playLog = []
        if let files = try? FileManager.default.contentsOfDirectory(
            at: DiskStore.localMusicDirectory,
            includingPropertiesForKeys: nil
        ) {
            for file in files {
                DiskStore.removeFile(at: file)
            }
        }
        DiskStore.remove("library.json")
    }
}

// MARK: - Playlist transfer codec (M3U / JSON)

/// One parsed M3U item: the display metadata from `#EXTINF`, an optional exact
/// track payload from our own `#ROYMTRACK` extension and its location line.
struct M3UEntry: Sendable {
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval?
    var location: String?
    var encodedTrack: Track?

    func label(fallbackIndex: Int) -> String {
        let trimmedTitle = title.lxTrimmed
        guard !trimmedTitle.isEmpty else { return String(localized: "第 \(fallbackIndex) 项") }
        let trimmedArtist = artist.lxTrimmed
        return trimmedArtist.isEmpty ? "「\(trimmedTitle)」" : "「\(trimmedArtist) - \(trimmedTitle)」"
    }
}

struct M3UImportPayload: Sendable {
    var name: String?
    var entries: [M3UEntry]
}

struct PlaylistImportPayload: Sendable {
    var playlists: [Playlist] = []
    var tracks: [Track] = []
    var favorites: [Track] = []
}

/// JSON envelope written by the playlist exporter.
struct PlaylistExportDocument: Codable {
    var format: String
    var version: Int
    var exportedAt: Date
    var playlist: Playlist
}

enum PlaylistTransferCodec {
    static let formatIdentifier = "roymusic.playlist"
    static let formatVersion = 1

    // MARK: M3U export

    static func m3u(for playlist: Playlist) -> String {
        var lines = ["#EXTM3U", "#PLAYLIST:\(sanitizedHeader(playlist.name))"]
        for track in playlist.tracks {
            lines.append(
                "#EXTINF:\(extinfSeconds(track.duration)),\(sanitizedHeader(track.artist)) - \(sanitizedHeader(track.title))"
            )
            if track.kind == .remote || track.kind == .demo {
                if let data = try? JSONEncoder().encode(track) {
                    lines.append("#ROYMTRACK:\(data.base64EncodedString())")
                }
            }
            lines.append(outputLocation(for: track))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func extinfSeconds(_ duration: TimeInterval?) -> Int {
        guard let duration, duration.isFinite, duration > 0 else { return -1 }
        // M3U stores whole seconds; clamp to avoid trapping on absurd metadata.
        return Int(min(duration, 9_999_999).rounded())
    }

    private static func sanitizedHeader(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .lxTrimmed
    }

    private static func outputLocation(for track: Track) -> String {
        switch track.kind {
        case .local:
            if let resource = track.resource, !resource.isEmpty {
                return DiskStore.localMusicDirectory.appendingPathComponent(resource).absoluteString
            }
        case .downloaded:
            if let resource = track.resource, !resource.isEmpty {
                return DiskStore.downloadsDirectory.appendingPathComponent(resource).absoluteString
            }
        case .demo:
            return demoLocation(for: track)
        case .remote:
            return remoteLocation(for: track)
        }
        return missingLocation(for: track)
    }

    private static func remoteLocation(for track: Track) -> String {
        var components = URLComponents()
        components.scheme = "roym"
        components.host = "remote"
        var items: [URLQueryItem] = []
        if let sourceID = track.sourceID, !sourceID.isEmpty {
            items.append(URLQueryItem(name: "source", value: sourceID))
        }
        if let remoteID = track.remoteID, !remoteID.isEmpty {
            items.append(URLQueryItem(name: "id", value: remoteID))
        }
        items.append(URLQueryItem(name: "title", value: track.title))
        items.append(URLQueryItem(name: "artist", value: track.artist))
        if !track.album.isEmpty {
            items.append(URLQueryItem(name: "album", value: track.album))
        }
        if let duration = track.duration, duration.isFinite, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(duration)))
        }
        components.queryItems = items
        return components.string ?? "roym://remote"
    }

    private static func demoLocation(for track: Track) -> String {
        var components = URLComponents()
        components.scheme = "roym"
        components.host = "demo"
        components.queryItems = [
            URLQueryItem(name: "title", value: track.title),
            URLQueryItem(name: "artist", value: track.artist)
        ]
        return components.string ?? "roym://demo"
    }

    private static func missingLocation(for track: Track) -> String {
        var components = URLComponents()
        components.scheme = "roym"
        components.host = "missing"
        components.queryItems = [
            URLQueryItem(name: "title", value: track.title),
            URLQueryItem(name: "artist", value: track.artist)
        ]
        return components.string ?? "roym://missing"
    }

    // MARK: M3U import

    static func decodeM3U(_ data: Data) -> M3UImportPayload {
        let text = decodeText(data)
        var payload = M3UImportPayload(name: nil, entries: [])

        var pendingTitle = ""
        var pendingArtist = ""
        var pendingDuration: TimeInterval?
        var pendingTrack: Track?
        var hasPending = false

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.lxTrimmed
            guard !line.isEmpty else { continue }

            if line.hasPrefix("#") {
                if line.hasPrefix("#EXTINF:") {
                    let body = String(line.dropFirst("#EXTINF:".count))
                    let parsed = parseExtinf(body)
                    pendingDuration = parsed.duration
                    if let display = parsed.display {
                        let split = splitDisplay(display)
                        pendingArtist = split.artist
                        pendingTitle = split.title
                    }
                    hasPending = true
                } else if line.hasPrefix("#ROYMTRACK:") {
                    let body = String(line.dropFirst("#ROYMTRACK:".count))
                    if let data = Data(base64Encoded: body, options: .ignoreUnknownCharacters),
                       let track = try? JSONDecoder().decode(Track.self, from: data) {
                        pendingTrack = track
                        if pendingTitle.isEmpty { pendingTitle = track.title }
                        if pendingArtist.isEmpty { pendingArtist = track.artist }
                        if pendingDuration == nil { pendingDuration = track.duration }
                        hasPending = true
                    }
                } else if line.hasPrefix("#PLAYLIST:") {
                    payload.name = String(line.dropFirst("#PLAYLIST:".count)).lxTrimmed
                }
                // Other comments (#EXTALBUM, #EXTVLCOPT, …) are ignored.
                continue
            }

            // A non-comment line is a location and closes the current entry.
            let fallbackTitle = (line as NSString).lastPathComponent
            payload.entries.append(
                M3UEntry(
                    title: pendingTitle.isEmpty ? fallbackTitle : pendingTitle,
                    artist: pendingArtist,
                    album: pendingTrack?.album ?? "",
                    duration: pendingDuration,
                    location: line,
                    encodedTrack: pendingTrack
                )
            )
            pendingTitle = ""
            pendingArtist = ""
            pendingDuration = nil
            pendingTrack = nil
            hasPending = false
        }

        if hasPending, pendingTrack != nil || !pendingTitle.isEmpty {
            payload.entries.append(
                M3UEntry(
                    title: pendingTitle,
                    artist: pendingArtist,
                    album: pendingTrack?.album ?? "",
                    duration: pendingDuration,
                    location: nil,
                    encodedTrack: pendingTrack
                )
            )
        }
        return payload
    }

    private static func decodeText(_ data: Data) -> String {
        let prefix = [UInt8](data.prefix(2))
        if prefix == [0xFF, 0xFE] || prefix == [0xFE, 0xFF] {
            if let text = String(data: data, encoding: .utf16) {
                return stripBOM(text)
            }
        }
        if let text = String(data: data, encoding: .utf8) {
            return stripBOM(text)
        }
        if let text = String(data: data, encoding: .utf16) {
            return stripBOM(text)
        }
        if let text = String(data: data, encoding: .isoLatin1) {
            return text
        }
        return ""
    }

    private static func stripBOM(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    private static func parseExtinf(_ body: String) -> (duration: TimeInterval?, display: String?) {
        guard let comma = body.firstIndex(of: ",") else {
            let duration = TimeInterval(body.lxTrimmed)
            return (duration.flatMap { $0 > 0 ? $0 : nil }, nil)
        }
        let durationText = String(body[..<comma]).lxTrimmed
        let display = String(body[body.index(after: comma)...]).lxTrimmed
        let duration = TimeInterval(durationText)
        return (duration.flatMap { $0 > 0 ? $0 : nil }, display.isEmpty ? nil : display)
    }

    private static func splitDisplay(_ display: String) -> (artist: String, title: String) {
        if let range = display.range(of: " - ") {
            let artist = String(display[..<range.lowerBound]).lxTrimmed
            let title = String(display[range.upperBound...]).lxTrimmed
            if !title.isEmpty {
                return (artist, title)
            }
        }
        return ("", display)
    }

    /// Resolves a location line to a local file URL. Only `file:` URLs, absolute
    /// POSIX paths and paths relative to the M3U file are treated as local.
    static func localFileURL(from location: String, baseDirectory: URL?) -> URL? {
        let trimmed = location.lxTrimmed
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("file:") {
            if let url = URL(string: trimmed), url.isFileURL {
                return url.standardizedFileURL
            }
            if let decoded = trimmed.removingPercentEncoding {
                if let url = URL(string: decoded), url.isFileURL {
                    return url.standardizedFileURL
                }
                // Unencoded spaces make URL(string:) fail; rebuild the path.
                if decoded.lowercased().hasPrefix("file://") {
                    let path = String(decoded.dropFirst("file://".count))
                    if path.hasPrefix("/") {
                        return URL(fileURLWithPath: path).standardizedFileURL
                    }
                }
            }
            return nil
        }

        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed).standardizedFileURL
        }

        let expanded = (trimmed as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }

        // Relative paths; skip URL schemes and Windows drive paths.
        guard let baseDirectory,
              !trimmed.contains("://"),
              !trimmed.contains(":") else { return nil }
        let relative = trimmed.removingPercentEncoding ?? trimmed
        return baseDirectory.appendingPathComponent(relative).standardizedFileURL
    }

    static func remoteTrack(from url: URL) -> Track? {
        guard url.scheme?.lowercased() == "roym", url.host?.lowercased() == "remote" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }
        guard let sourceID = value("source")?.lxTrimmed, !sourceID.isEmpty,
              let remoteID = value("id")?.lxTrimmed, !remoteID.isEmpty else {
            return nil
        }
        let title = value("title")?.lxTrimmed ?? ""
        let artist = value("artist")?.lxTrimmed ?? ""
        let album = value("album")?.lxTrimmed ?? ""
        let duration = value("duration").flatMap { TimeInterval($0) }
        return Track(
            id: "remote::\(sourceID)::\(remoteID)",
            title: title.isEmpty ? remoteID : title,
            artist: artist.isEmpty ? String(localized: "未知歌手") : artist,
            album: album,
            duration: duration,
            coverURL: nil,
            coverAssetName: nil,
            kind: .remote,
            sourceID: sourceID,
            remoteID: remoteID,
            resource: nil,
            qualities: [],
            alternates: []
        )
    }

    static func demoTrack(from url: URL) -> Track? {
        guard url.scheme?.lowercased() == "roym", url.host?.lowercased() == "demo" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let title = items.first { $0.name == "title" }?.value?.lxTrimmed ?? ""
        guard !title.isEmpty else { return nil }
        return DemoLibrary.shared.tracks.first { $0.title.lxFolded == title.lxFolded }
    }

    // MARK: JSON

    static func jsonData(for playlist: Playlist) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let document = PlaylistExportDocument(
            format: formatIdentifier,
            version: formatVersion,
            exportedAt: Date(),
            playlist: playlist
        )
        if let data = try? encoder.encode(document) {
            return data
        }
        // Keep the export usable even if the envelope somehow fails to encode.
        return try? encoder.encode(playlist)
    }

    private struct FlexibleJSONPayload: Codable {
        var playlists: [Playlist]?
        var favorites: [Track]?
        var tracks: [Track]?
        var playlist: Playlist?
    }

    static func decodeJSON(_ data: Data) -> PlaylistImportPayload? {
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        // Also accept the default Foundation date encoding (seconds since the
        // reference date) so hand-written or third-party playlist JSON works.
        let rawDecoder = JSONDecoder()
        rawDecoder.dateDecodingStrategy = .deferredToDate

        // Try the typed shapes with both date encodings before falling back to
        // the loose snapshot parser, so a bare Playlist with numeric dates is
        // restored with its name instead of being treated as a bare track list.
        for decoder in [isoDecoder, rawDecoder] {
            if let payload = decodeTypedJSONPayload(data, using: decoder) {
                return payload
            }
        }
        for decoder in [isoDecoder, rawDecoder] {
            if let payload = decodeFlexibleJSONPayload(data, using: decoder) {
                return payload
            }
        }
        return nil
    }

    private static func decodeTypedJSONPayload(
        _ data: Data,
        using decoder: JSONDecoder
    ) -> PlaylistImportPayload? {
        if let document = try? decoder.decode(PlaylistExportDocument.self, from: data) {
            return PlaylistImportPayload(playlists: [document.playlist])
        }
        if let playlists = try? decoder.decode([Playlist].self, from: data) {
            return PlaylistImportPayload(playlists: playlists)
        }
        if let playlist = try? decoder.decode(Playlist.self, from: data) {
            return PlaylistImportPayload(playlists: [playlist])
        }
        if let tracks = try? decoder.decode([Track].self, from: data) {
            return PlaylistImportPayload(tracks: tracks)
        }
        return nil
    }

    private static func decodeFlexibleJSONPayload(
        _ data: Data,
        using decoder: JSONDecoder
    ) -> PlaylistImportPayload? {
        if let flexible = try? decoder.decode(FlexibleJSONPayload.self, from: data) {
            var payload = PlaylistImportPayload()
            payload.playlists = flexible.playlists ?? []
            payload.tracks = flexible.tracks ?? []
            payload.favorites = flexible.favorites ?? []
            if let playlist = flexible.playlist {
                payload.playlists.append(playlist)
            }
            if !payload.playlists.isEmpty || !payload.tracks.isEmpty || !payload.favorites.isEmpty {
                return payload
            }
        }
        return nil
    }
}
