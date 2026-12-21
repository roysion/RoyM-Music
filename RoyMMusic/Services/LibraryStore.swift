import Foundation
import Combine
import AVFoundation

struct LocalImportSummary: Sendable {
    let added: Int
    let failures: [String]
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var favorites: [Track] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var history: [Track] = []
    @Published private(set) var localTracks: [Track] = []
    @Published private(set) var isImporting = false

    private struct Snapshot: Codable {
        var favorites: [Track] = []
        var playlists: [Playlist] = []
        var history: [Track] = []
        var localTracks: [Track] = []
    }

    init() {
        if let snapshot = DiskStore.load(Snapshot.self, from: "library.json") {
            favorites = snapshot.favorites
            playlists = snapshot.playlists
            history = snapshot.history
            localTracks = snapshot.localTracks
        }
    }

    private func persist() {
        DiskStore.save(
            Snapshot(favorites: favorites, playlists: playlists, history: history, localTracks: localTracks),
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
        persist()
    }

    func clearHistory() {
        history = []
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
        guard !urls.isEmpty else { return LocalImportSummary(added: 0, failures: []) }
        isImporting = true
        defer { isImporting = false }

        var imported: [Track] = []
        var failures: [String] = []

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
                if artist.isEmpty { artist = "本地文件" }
                let duration: TimeInterval? = {
                    guard let value = loadedDuration?.seconds, value.isFinite, value > 0 else { return nil }
                    return value
                }()

                let track = Track(
                    id: "local::\(fileName)",
                    title: title,
                    artist: artist,
                    album: album.isEmpty ? "本地音乐" : album,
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
        return LocalImportSummary(added: imported.count, failures: failures)
    }

    func deleteLocalTrack(_ track: Track) {
        if let resource = track.resource {
            DiskStore.removeFile(at: DiskStore.localMusicDirectory.appendingPathComponent(resource))
        }
        localTracks.removeAll { $0.id == track.id }
        let key = track.identityKey
        favorites.removeAll { $0.identityKey == key }
        history.removeAll { $0.identityKey == key }
        for index in playlists.indices {
            playlists[index].tracks.removeAll { $0.identityKey == key }
        }
        persist()
    }

    // MARK: - Reset and maintenance

    func reset() {
        favorites = []
        playlists = []
        history = []
        localTracks = []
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
