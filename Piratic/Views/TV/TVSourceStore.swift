//
//  TVSourceStore.swift
//  Piratic
//
//  The TV page's own sources (Sasha, 2026-12-04: the TV page was always going to get an
//  add button — let it connect the viewer's own channels right away): an IPTV playlist
//  (M3U + XMLTV guide), a Plex server's Live TV, a Jellyfin server's Live TV. kino.pub's
//  channels stay their own section, shown while kino.pub is connected.
//
//  A source's channels are `TVChannel`s like kino.pub's, so the grid, the live player and
//  its guide work on them unchanged. Their ids are negative (a hash of the source and the
//  channel), never a kino.pub id. A playlist channel carries its stream; a server channel
//  is tuned when it is played (`playable(_:)`).
//
//  Where it is kept: the Keychain, never a file or UserDefaults — a playlist URL often
//  holds the provider's login. Playlists go to the iCloud Keychain, so the Apple TV gets
//  the playlist added on the Mac; Plex and Jellyfin sessions stay on the device that
//  signed in (each server keys its session to the device). Channel lists and guides are
//  cached under Caches for the first frame.
//

import Foundation
import KinoPubBackend
import Observation
import PiraticLogging
import OSLog

struct TVSource: Codable, Identifiable, Hashable, Sendable {
  enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
    var id: String { rawValue }

    case playlist, plex, jellyfin

    var title: String {
      switch self {
      case .playlist: "TVSource_Kind_Playlist".localized
      case .plex: "Plex"
      case .jellyfin: "Jellyfin"
      }
    }

    var systemImage: String {
      switch self {
      case .playlist: "list.and.film"
      case .plex: "server.rack"
      case .jellyfin: "server.rack"
      }
    }
  }

  var id = UUID()
  var kind: Kind
  var name: String
  /// Playlist: the M3U address; Plex / Jellyfin: the server's address.
  var url: URL
  /// Playlist: the guide the viewer typed, over the one the playlist names.
  var guideURL: URL?
  /// Plex: the server's machine id; Jellyfin: the user id.
  var accountID: String?
  var userName: String?
  /// Plex server token / Jellyfin access token.
  var token: String?
  var addedAt = Date()

  var syncsAcrossDevices: Bool { kind == .playlist }
}

/// Where a source's channel came from: what to tune and what to look up in the guide.
struct TVSourceChannel: Codable, Hashable, Sendable {
  let sourceID: UUID
  /// Jellyfin channel id / Plex channel identifier; the stream for a playlist.
  let providerID: String
  var dvrKey: String?
  var guideID: String?
  var guideNames: [String] = []
  var group: String?
  /// Plex: the lineup's guide path.
  var guidePath: String?
}

private extension Key where Value == [TVSource] {
  static var tvSources: Key<[TVSource]> { .init(rawValue: "sources") }
}

@Observable
@MainActor
final class TVSourceStore {
  static let shared = TVSourceStore()

  private(set) var sources: [TVSource] = []
  private(set) var channels: [UUID: [TVChannel]] = [:]
  private(set) var errors: [UUID: String] = [:]
  private(set) var loading: Set<UUID> = []
  private(set) var schedules: [Int: [EPGProgram]] = [:]
  private var info: [Int: TVSourceChannel] = [:]
  private var loadedAt: [UUID: Date] = [:]

  /// Channels and guides are asked again after this long.
  static let freshness: TimeInterval = 3 * 3600

  nonisolated private static let syncedStorage = KeychainStorageImpl(service: "com.soda.kinopub.tvsources")
  nonisolated private static let localStorage = KeychainStorageImpl(service: "com.soda.kinopub.tvsources.device",
                                                                    syncsAcrossDevices: false)

  private init() {
    let synced: [TVSource] = Self.syncedStorage.object(for: .tvSources) ?? []
    let local: [TVSource] = Self.localStorage.object(for: .tvSources) ?? []
    sources = (synced + local).sorted { $0.addedAt < $1.addedAt }
    for source in sources { restoreCache(source) }
#if DEBUG
    // `-PIRATICAddPlaylist <url>`: adds that playlist once (UI checks without typing).
    if let text = UserDefaults.standard.string(forKey: "PIRATICAddPlaylist"), let url = URL(string: text),
       !sources.contains(where: { $0.url == url }) {
      add(TVSource(kind: .playlist, name: Self.defaultName(for: url), url: url))
    }
#endif
  }

  var hasSources: Bool { !sources.isEmpty }

  func source(id: UUID) -> TVSource? { sources.first { $0.id == id } }

  func origin(of channel: TVChannel) -> TVSourceChannel? { info[channel.id] }

  nonisolated static func isOwn(_ channel: TVChannel) -> Bool { channel.id < 0 }

  // MARK: - Editing

  func add(_ source: TVSource) {
    sources.append(source)
    save()
    Task { await load(source, force: true) }
  }

  /// A playlist's name when the viewer gave none: its file name («ae» for
  /// …/streams/ae.m3u) on a generic host, else the host — a GitHub or CDN host names
  /// nothing.
  nonisolated static func defaultName(for url: URL) -> String {
    let file = url.deletingPathExtension().lastPathComponent
    let generic = ["", "/", "playlist", "get", "index", "tv", "iptv", "list"]
    if !generic.contains(file.lowercased()), !file.contains(".php") { return file }
    // A GitHub-hosted list: its owner («Free-TV» for raw.githubusercontent.com/Free-TV/…).
    let host = url.host() ?? ""
    let parts = url.pathComponents.filter { $0 != "/" }
    if host == "raw.githubusercontent.com" || host == "github.com", let owner = parts.first { return owner }
    if host.hasSuffix(".github.io"), let owner = host.split(separator: ".").first { return String(owner) }
    return host.isEmpty ? "IPTV" : host
  }

  func rename(_ id: UUID, to name: String) {
    guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
    sources[index].name = name
    save()
  }

  func remove(_ id: UUID) {
    guard let source = source(id: id) else { return }
    forget(source)
    save()
    if source.kind == .jellyfin, let token = source.token {
      let client = JellyfinClient(baseURL: source.url, token: token, userID: source.accountID)
      Task { await client.signOut() }
    }
  }

  /// Drops `source` and everything loaded for it from this device (no save).
  private func forget(_ source: TVSource) {
    let id = source.id
    sources.removeAll { $0.id == id }
    for channel in channels[id] ?? [] {
      info[channel.id] = nil
      schedules[channel.id] = nil
    }
    channels[id] = nil
    errors[id] = nil
    loadedAt[id] = nil
    if let url = Self.cacheURL(id) { try? FileManager.default.removeItem(at: url) }
  }

  private func save() {
    Self.syncedStorage.setObject(sources.filter(\.syncsAcrossDevices), for: .tvSources)
    Self.localStorage.setObject(sources.filter { !$0.syncsAcrossDevices }, for: .tvSources)
  }

  // MARK: - Loading

  /// Every source whose channels are older than `freshness` (or all, `force`).
  func refresh(force: Bool = false) async {
    // A playlist added on another device arrives through the iCloud Keychain.
    // Removed or renamed there arrives the same way: the synced part is taken as stored
    // (else the next save here would bring a removed playlist back); device-only Plex and
    // Jellyfin sources stay as they are.
    if let synced: [TVSource] = Self.syncedStorage.object(for: .tvSources) {
      let syncedIDs = Set(synced.map(\.id))
      for gone in sources where gone.syncsAcrossDevices && !syncedIDs.contains(gone.id) {
        forget(gone)
      }
      for source in synced {
        if let index = sources.firstIndex(where: { $0.id == source.id }) {
          sources[index].name = source.name
          sources[index].url = source.url
          if source.guideURL != nil { sources[index].guideURL = source.guideURL }
        } else {
          sources.append(source)
        }
      }
    }
    // Loads belong to the store, not to the page asking: leaving the page (or its task
    // being restarted) must not cancel a playlist halfway and show «cancelled».
    let tasks = sources.map { source in Task { await self.load(source, force: force) } }
    for task in tasks { await task.value }
  }

  func load(_ source: TVSource, force: Bool = false) async {
    if !force, let at = loadedAt[source.id], Date().timeIntervalSince(at) < Self.freshness { return }
    guard !loading.contains(source.id) else { return }
    loading.insert(source.id)
    defer { loading.remove(source.id) }
    do {
      let loaded = try await Self.fetch(source)
      guard self.source(id: source.id) != nil else { return }
      apply(loaded, to: source)
      errors[source.id] = nil
      loadedAt[source.id] = Date()
      let guide = await Self.fetchGuide(source, loaded: loaded)
      guard self.source(id: source.id) != nil else { return }
      schedules.merge(guide) { _, new in new }
      // A guide that failed (empty) leaves the schedules already known, on disk too.
      var kept: [Int: [EPGProgram]] = [:]
      for entry in loaded.channels { kept[entry.channel.id] = schedules[entry.channel.id] }
      saveCache(source.id, loaded: loaded, guide: kept)
    } catch is CancellationError {
      return
    } catch let error as URLError where error.code == .cancelled {
      return
    } catch {
      Logger.app.info("TV source \(source.kind.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
      errors[source.id] = error.localizedDescription
    }
  }

  private func apply(_ loaded: Loaded, to source: TVSource) {
    for old in channels[source.id] ?? [] { info[old.id] = nil }
    channels[source.id] = loaded.channels.map(\.channel)
    for entry in loaded.channels { info[entry.channel.id] = entry.origin }
    if let guideURL = loaded.playlistGuide, source.guideURL == nil,
       let index = sources.firstIndex(where: { $0.id == source.id }), sources[index].guideURL == nil {
      // Remembered so the Edit sheet shows which guide is used.
      sources[index].guideURL = guideURL
      save()
    }
  }

  /// A channel ready for the player: a playlist channel as it is, a server channel tuned.
  /// The tuner stays open, kept alive every 10 s, until the player leaves the channel
  /// (`endSession`). A source still closing its previous tuner is waited for first:
  /// Jellyfin keys a live stream per channel, and opening while a close is in flight
  /// leaks the tuner (Sodalite's `LiveTunerGate`).
  func playable(_ channel: TVChannel) async throws -> TVChannel {
    guard let origin = info[channel.id], let source = source(id: origin.sourceID) else { return channel }
    guard source.kind != .playlist else { return channel }
    // A second select of the same channel while it is being tuned joins that tune:
    // opening another would hold a second tuner nobody closes.
    if let pending = opening[channel.id] { return try await pending.value }
    let task = Task { try await self.tune(channel, origin: origin, source: source) }
    opening[channel.id] = task
    defer { opening[channel.id] = nil }
    return try await task.value
  }

  private func tune(_ channel: TVChannel, origin: TVSourceChannel, source: TVSource) async throws -> TVChannel {
    if sessions[channel.id] != nil { endSession(channelID: channel.id) }
    await closing[source.id]?.value
    let url: URL
    let session: LiveSession
    switch source.kind {
    case .playlist:
      return channel
    case .jellyfin:
      let client = JellyfinClient(baseURL: source.url, token: source.token, userID: source.accountID)
      let stream = try await client.openStream(channelID: origin.providerID)
      url = stream.url
      let started = Date()
      session = LiveSession(
        sourceID: source.id,
        stream: url.absoluteString,
        keepalive: Task.detached {
          await client.reportPlaying(stream, seconds: 0, first: true)
          while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { break }
            await client.reportPlaying(stream, seconds: Date().timeIntervalSince(started), first: false)
          }
        },
        stop: { await client.close(stream, seconds: Date().timeIntervalSince(started)) })
    case .plex:
      guard let token = source.token, let dvrKey = origin.dvrKey else { throw PlexServerClient.ClientError.noStream }
      let client = PlexServerClient(baseURL: source.url, token: token)
      let stream = try await client.tune(dvrKey: dvrKey, channel: origin.providerID)
      url = stream.url
      let started = Date()
      session = LiveSession(
        sourceID: source.id,
        stream: url.absoluteString,
        keepalive: Task.detached {
          try? await Task.sleep(for: .seconds(3))
          while !Task.isCancelled {
            await client.timeline(stream, state: "playing", seconds: Date().timeIntervalSince(started))
            try? await Task.sleep(for: .seconds(10))
          }
        },
        stop: { await client.stop(stream, seconds: Date().timeIntervalSince(started)) })
    }
    if sessions[channel.id] != nil { endSession(channelID: channel.id) }
    sessions[channel.id] = session
    return TVChannel(id: channel.id, title: channel.title, name: channel.name, logo: channel.logo, stream: url.absoluteString)
  }

  /// One open tuner on a server: its keepalive, and how it is closed.
  private struct LiveSession {
    let sourceID: UUID
    /// The URL the player was given; only that playback may end this session.
    let stream: String
    let keepalive: Task<Void, Never>
    let stop: @Sendable () async -> Void
  }

  private var sessions: [Int: LiveSession] = [:]
  /// Tunes in flight, per channel.
  private var opening: [Int: Task<TVChannel, Error>] = [:]
  /// Each source's closes in flight, in order.
  private var closing: [UUID: Task<Void, Never>] = [:]

  /// The player left `channelID` (closed, or moved to another item): stop its keepalive
  /// and close its tuner.
  /// `stream` names the playback that ended: a channel tuned again since (same id,
  /// new URL) keeps its new tuner.
  func endSession(channelID: Int, stream: String? = nil) {
    guard let current = sessions[channelID], stream == nil || current.stream == stream else { return }
    guard let session = sessions.removeValue(forKey: channelID) else { return }
    session.keepalive.cancel()
    let previous = closing[session.sourceID]
    let stop = session.stop
    closing[session.sourceID] = Task {
      await previous?.value
      await stop()
    }
  }

  /// The guide of the viewer's own channels among `ids` (`EPGServiceImpl` asks for them).
  func schedules(for ids: [Int]) -> [Int: [EPGProgram]] {
    var result: [Int: [EPGProgram]] = [:]
    for id in ids { result[id] = schedules[id] }
    return result
  }

  /// The channels the live player offers beside `channel`: the rest of its playlist.
  /// Server channels are tuned on demand, so only playlist channels are offered.
  func siblings(of channel: TVChannel) -> [TVChannel]? {
    guard let origin = info[channel.id], let source = source(id: origin.sourceID),
          source.kind == .playlist else { return nil }
    return channels[source.id]
  }

  // MARK: - Fetching (off the main actor)

  struct Loaded: Codable, Sendable {
    struct Entry: Codable, Sendable {
      let channel: TVChannel
      let origin: TVSourceChannel
    }
    var channels: [Entry]
    var playlistGuide: URL?
  }

  /// A stable negative id for a channel of a source, never a kino.pub id (they are > 0).
  nonisolated static func channelID(source: UUID, key: String) -> Int {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in (source.uuidString + "|" + key).utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x100000001b3
    }
    return -Int(hash & 0x1F_FFFF_FFFF_FFFF) - 1
  }

  nonisolated private static func fetch(_ source: TVSource) async throws -> Loaded {
    switch source.kind {
    case .playlist:
      var request = URLRequest(url: source.url)
      request.timeoutInterval = 30
      let (data, response) = try await URLSession.shared.data(for: request)
      if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw JellyfinClient.ClientError.http(http.statusCode)
      }
      let playlist = try M3UPlaylist.decode(data)
      var seen = Set<Int>()
      let entries = playlist.entries.compactMap { entry -> Loaded.Entry? in
        let id = channelID(source: source.id, key: entry.stream)
        guard seen.insert(id).inserted else { return nil }
        return Loaded.Entry(
          channel: TVChannel(id: id, title: entry.name, name: entry.guideName, logo: entry.logo, stream: entry.stream),
          origin: TVSourceChannel(sourceID: source.id, providerID: entry.stream, guideID: entry.guideID,
                                  guideNames: [entry.name, entry.guideName].compactMap { $0 }, group: entry.group))
      }
      return Loaded(channels: entries, playlistGuide: playlist.guideURLs.first)
    case .jellyfin:
      let client = JellyfinClient(baseURL: source.url, token: source.token, userID: source.accountID)
      let list = try await client.channels()
      return Loaded(channels: list.map { channel in
        let id = channelID(source: source.id, key: channel.id)
        return Loaded.Entry(
          channel: TVChannel(id: id, title: channel.name, name: channel.number,
                             logo: client.logoURL(for: channel)?.absoluteString, stream: ""),
          origin: TVSourceChannel(sourceID: source.id, providerID: channel.id))
      })
    case .plex:
      guard let token = source.token else { throw PlexServerClient.ClientError.noServer }
      let client = PlexServerClient(baseURL: source.url, token: token)
      let list = try await client.channels()
      return Loaded(channels: list.map { channel in
        let id = channelID(source: source.id, key: channel.identifier)
        return Loaded.Entry(
          channel: TVChannel(id: id, title: channel.title, name: channel.number,
                             logo: channel.thumb?.absoluteString, stream: ""),
          origin: TVSourceChannel(sourceID: source.id, providerID: channel.identifier,
                                  dvrKey: channel.dvrKey, guidePath: channel.lineup))
      })
    }
  }

  nonisolated private static func fetchGuide(_ source: TVSource, loaded: Loaded) async -> [Int: [EPGProgram]] {
    let now = Date()
    let from = now - XMLTVGuide.window.before
    do {
      switch source.kind {
      case .playlist:
        guard let url = source.guideURL ?? loaded.playlistGuide else { return [:] }
        let wanted = loaded.channels.map {
          XMLTVGuide.Wanted(channelID: $0.channel.id, guideID: $0.origin.guideID, names: $0.origin.guideNames)
        }
        return try await XMLTVGuide.schedules(from: url, for: wanted, now: now)
      case .jellyfin:
        let client = JellyfinClient(baseURL: source.url, token: source.token, userID: source.accountID)
        let byChannel = try await client.programmes(from: from, to: now + 12 * 3600)
        return byID(byChannel, loaded: loaded)
      case .plex:
        guard let token = source.token else { return [:] }
        let client = PlexServerClient(baseURL: source.url, token: token)
        let gridPaths = Array(Set(loaded.channels.compactMap(\.origin.guidePath)))
        let byChannel = try await client.programmes(gridPaths: gridPaths, from: from, to: now + 12 * 3600)
        return byID(byChannel, loaded: loaded)
      }
    } catch {
      Logger.app.info("TV source guide failed: \(error.localizedDescription, privacy: .public)")
      return [:]
    }
  }

  nonisolated private static func byID(_ byProvider: [String: [EPGProgram]], loaded: Loaded) -> [Int: [EPGProgram]] {
    var result: [Int: [EPGProgram]] = [:]
    for entry in loaded.channels {
      if let programmes = byProvider[entry.origin.providerID] {
        result[entry.channel.id] = programmes.sorted { $0.start < $1.start }
      }
    }
    return result
  }

  // MARK: - Cache (Caches/, first frame only)

  private struct Cached: Codable, Sendable {
    let loaded: Loaded
    let guide: [Int: [EPGProgram]]
  }

  private static func cacheURL(_ id: UUID) -> URL? {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("TVSources", isDirectory: true)
      .appendingPathComponent("\(id.uuidString).json")
  }

  private func restoreCache(_ source: TVSource) {
    guard let url = Self.cacheURL(source.id), let data = try? Data(contentsOf: url),
          let cached = try? JSONDecoder().decode(Cached.self, from: data) else { return }
    channels[source.id] = cached.loaded.channels.map(\.channel)
    for entry in cached.loaded.channels { info[entry.channel.id] = entry.origin }
    schedules.merge(cached.guide) { _, new in new }
  }

  private func saveCache(_ id: UUID, loaded: Loaded, guide: [Int: [EPGProgram]]) {
    guard let url = Self.cacheURL(id) else { return }
    let payload = Cached(loaded: loaded, guide: guide)
    Task.detached(priority: .utility) {
      guard let data = try? JSONEncoder().encode(payload) else { return }
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? data.write(to: url, options: .atomic)
    }
  }
}
