//
//  ExternalSubtitleInjection.swift
//  Piratic
//
//  Subtitles from OpenSubtitles, SubDL and SubSource, offered in the system player's own
//  Subtitles menu when kino.pub's stream has none in a language the viewer reads
//  (Sasha, 2026-12-01: «чтобы подгружались оттуда когда у кинопаба их нет а нужны»).
//
//  How: the master playlist already goes through `HLSMasterResourceLoader`. When a
//  service is connected, the loader hands the master here before answering; each missing
//  language one of the services has gets a `SUBTITLES` rendition whose playlist lives on
//  our own scheme. AVPlayer asks for that playlist, and for its one WebVTT segment, only
//  when the rendition is selected — so the counted download (OpenSubtitles: 5 or 20 a day)
//  happens only for a track the viewer actually shows, never for every title opened.
//
//  The search runs while the master is fetched and is waited for `searchDeadline` at most:
//  a slow service costs that much of the first frame, then the stream opens without it.
//

import AVFoundation
import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticMetadata
import Synchronization
import UniformTypeIdentifiers

/// What the services are asked about, in the official numbering.
struct ExternalSubtitleTarget: Sendable, Hashable {
  let imdb: String
  let season: Int?
  let episode: Int?
}

// MARK: - Credentials

/// The viewer's keys as Settings › Integrations keeps them: checked and switched on.
struct KeychainSubtitleCredentials: ExternalSubtitleCredentialsProviding {
  func apiKey(for provider: ExternalSubtitleProviderID) -> String? {
    ExternalSubtitlesAccess.keyProvider(provider).activeKey()
  }

  func openSubtitlesLogin() -> (username: String, password: String)? {
    IntegrationKeyProvider.openSubtitles.storedLogin()
  }
}

/// A key being checked in Settings, before it counts as connected.
struct DraftSubtitleCredentials: ExternalSubtitleCredentialsProviding {
  let provider: ExternalSubtitleProviderID
  let key: String
  let username: String?
  let password: String?

  func apiKey(for provider: ExternalSubtitleProviderID) -> String? {
    provider == self.provider ? key : nil
  }

  func openSubtitlesLogin() -> (username: String, password: String)? {
    guard provider == .openSubtitles, let username, !username.isEmpty, let password, !password.isEmpty else {
      return nil
    }
    return (username, password)
  }
}

enum ExternalSubtitlesAccess {
  static func keyProvider(_ provider: ExternalSubtitleProviderID) -> IntegrationKeyProvider {
    switch provider {
    case .openSubtitles: .openSubtitles
    case .subDL: .subDL
    case .subSource: .subSource
    }
  }

  /// The services with a checked key that is switched on.
  static var enabled: Set<ExternalSubtitleProviderID> {
    Set(ExternalSubtitleProviderID.allCases.filter { keyProvider($0).activeKey() != nil })
  }

  static var isConfigured: Bool { !enabled.isEmpty }

  static let sources = ExternalSubtitleSources(credentials: KeychainSubtitleCredentials())

  /// How many of the viewer's subtitle languages are looked for outside kino.pub: the
  /// first two, so a long list does not fan out into searches nobody will use.
  static let languageCount = 2
}

/// What was found and fetched this session: a title opened again (the next episode's
/// back button, a retry) asks nobody twice. Only finds are kept: a miss may be a network
/// error or a cancelled search, and is asked again next time.
private actor ExternalSubtitleCache {
  static let shared = ExternalSubtitleCache()

  private var found: [ExternalSubtitleQuery: ExternalSubtitleCandidate] = [:]
  private var texts: [String: String] = [:]

  /// The kept find, unless its service has been switched off since.
  func candidate(for query: ExternalSubtitleQuery,
                 enabled: Set<ExternalSubtitleProviderID>) -> ExternalSubtitleCandidate? {
    found[query].flatMap { enabled.contains($0.provider) ? $0 : nil }
  }

  func store(_ candidate: ExternalSubtitleCandidate, for query: ExternalSubtitleQuery) {
    if found.count > 200 { found.removeAll() }
    found[query] = candidate
  }

  func text(for offer: ExternalSubtitleInjection.Offer) -> String? { texts[Self.key(offer)] }

  func store(text: String, for offer: ExternalSubtitleInjection.Offer) {
    if texts.count > 20 { texts.removeAll() }
    texts[Self.key(offer)] = text
  }

  /// A season pack is one handle for every episode; the file picked from it is not.
  private static func key(_ offer: ExternalSubtitleInjection.Offer) -> String {
    "\(offer.candidate.provider.rawValue):\(offer.candidate.handle):\(offer.query.season ?? 0):\(offer.query.episode ?? 0)"
  }
}

// MARK: - Injection

final class ExternalSubtitleInjection: Sendable {

  static let host = "external-subtitles.piratic.invalid"
  static let searchDeadline: Double = 4

  struct Offer: Sendable {
    let query: ExternalSubtitleQuery
    let candidate: ExternalSubtitleCandidate
  }

  private struct Timing: Sendable {
    var duration: Double
    var mpegts: Int
  }

  /// Wanted languages, most preferred first, as language keys.
  let languages: [String]
  private let fallbackDuration: Double?
  private let token = UUID().uuidString.lowercased()
  private let search: Task<[Offer], Never>
  private let timing = Mutex<Timing?>(nil)
  private let offers = Mutex<[String: Offer]>([:])
  private let vttTasks = Mutex<[String: Task<Data, Never>]>([:])

  /// Starts searching straight away, in parallel with the master fetch.
  init(languages: [String], fallbackDuration: Double?,
       target: @escaping @Sendable () async -> ExternalSubtitleTarget?) {
    self.languages = languages
    self.fallbackDuration = fallbackDuration
    let enabled = ExternalSubtitlesAccess.enabled
    search = Task {
      guard let target = await target() else {
        Logger.app.info("external subtitles: no IMDb id, nothing to ask")
        return []
      }
      return await withTaskGroup(of: Offer?.self) { group in
        for language in languages {
          group.addTask {
            let query = ExternalSubtitleQuery(imdb: target.imdb, season: target.season,
                                              episode: target.episode, language: language)
            if let cached = await ExternalSubtitleCache.shared.candidate(for: query, enabled: enabled) {
              return Offer(query: query, candidate: cached)
            }
            guard let best = await ExternalSubtitlesAccess.sources.best(for: query, enabled: enabled) else {
              return nil
            }
            if !Task.isCancelled { await ExternalSubtitleCache.shared.store(best, for: query) }
            return Offer(query: query, candidate: best)
          }
        }
        var found: [Offer] = []
        for await offer in group { if let offer { found.append(offer) } }
        return found
      }
    }
  }

  deinit {
    search.cancel()
  }

  /// The master with a rendition added for every wanted language it lacks and a service
  /// has. Anything that goes wrong leaves the master as it was.
  func augment(_ master: String, baseURL: URL, session: URLSession) async -> String {
    let present = Set(HLSManifestParser.parse(master).renditions
      .filter { $0.type == "SUBTITLES" }
      .compactMap(\.language)
      .map(SubtitleTracks.languageKey))
    let missing = languages.filter { !present.contains($0) }
    guard !missing.isEmpty else {
      search.cancel()
      return master
    }
    guard let found = await Self.value(of: search, within: Self.searchDeadline) else {
      Logger.app.info("external subtitles: search ran past \(Self.searchDeadline)s, opening without")
      return master
    }
    let usable = missing.compactMap { language in found.first { $0.query.language == language } }
    guard !usable.isEmpty else {
      Logger.app.info("external subtitles: none found for \(missing.joined(separator: ","), privacy: .public)")
      return master
    }
    offers.withLock { stored in
      for offer in usable { stored[offer.query.language] = offer }
    }
    timing.withLock { $0 = nil }
    let probed = await Self.probeTiming(master: master, baseURL: baseURL, session: session)
    timing.withLock { $0 = Timing(duration: probed?.duration ?? fallbackDuration ?? 4 * 3600,
                                  mpegts: probed?.mpegts ?? 0) }
    let names = usable.map { "\($0.query.language)←\($0.candidate.provider.displayName)" }.joined(separator: ",")
    Logger.app.info("external subtitles: offering \(names, privacy: .public)")
    return Self.inject(usable.map { ($0.query.language, renditionName(for: $0)) }, into: master, token: token)
  }

  private func renditionName(for offer: Offer) -> String {
    let language = LanguageNames.name(for: offer.query.language)
    return "\(language.isEmpty ? offer.query.language : language) · \(offer.candidate.provider.displayName)"
  }

  // MARK: Master text

  /// One `EXT-X-MEDIA` line per language and per subtitle group the variants use; a master
  /// without subtitles gets a group of ours, named on every variant.
  static func inject(_ renditions: [(language: String, name: String)], into master: String, token: String) -> String {
    var lines = master.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var groups: [String] = []
    for line in lines where line.hasPrefix("#EXT-X-STREAM-INF:") {
      if let group = attribute("SUBTITLES", in: line), !groups.contains(group) { groups.append(group) }
    }
    if groups.isEmpty {
      let ours = "piratic-external-subs"
      groups = [ours]
      lines = lines.map { line in
        line.hasPrefix("#EXT-X-STREAM-INF:") ? line + ",SUBTITLES=\"\(ours)\"" : line
      }
    }
    var media: [String] = []
    for group in groups {
      for rendition in renditions {
        let name = rendition.name.replacingOccurrences(of: "\"", with: "'")
        let uri = "\(HLSMasterResourceLoader.scheme)://\(host)/\(token)/\(rendition.language).m3u8"
        media.append("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"\(group)\",NAME=\"\(name)\",LANGUAGE=\"\(rendition.language)\",AUTOSELECT=YES,DEFAULT=NO,FORCED=NO,URI=\"\(uri)\"")
      }
    }
    let insertAt = lines.firstIndex { $0.hasPrefix("#EXT-X-STREAM-INF:") }
      ?? lines.firstIndex { $0.hasPrefix("#EXTM3U") }.map { $0 + 1 } ?? 0
    lines.insert(contentsOf: media, at: insertAt)
    return lines.joined(separator: "\n")
  }

  static func attribute(_ name: String, in line: String) -> String? {
    guard let range = line.range(of: "\(name)=\"") else { return nil }
    let rest = line[range.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else { return nil }
    return String(rest[..<end])
  }

  // MARK: Serving

  func handles(_ url: URL) -> Bool {
    url.host() == Self.host && url.pathComponents.dropFirst().first == token
  }

  /// The playlist or the WebVTT segment for one of our renditions.
  func response(for url: URL) async -> (data: Data, contentType: String) {
    let file = url.lastPathComponent
    let language = (file as NSString).deletingPathExtension
    if file.hasSuffix(".m3u8") {
      let timing = timing.withLock { $0 } ?? Timing(duration: fallbackDuration ?? 4 * 3600, mpegts: 0)
      let segment = "\(HLSMasterResourceLoader.scheme)://\(Self.host)/\(token)/\(language).vtt"
      let playlist = """
      #EXTM3U
      #EXT-X-VERSION:3
      #EXT-X-TARGETDURATION:\(Int(timing.duration.rounded(.up)))
      #EXT-X-MEDIA-SEQUENCE:0
      #EXT-X-PLAYLIST-TYPE:VOD
      #EXTINF:\(String(format: "%.3f", timing.duration)),
      \(segment)
      #EXT-X-ENDLIST

      """
      return (Data(playlist.utf8), "public.m3u8-playlist")
    }
    return (await vtt(for: language), UTType("org.w3.webvtt")?.identifier ?? "public.plain-text")
  }

  /// Downloaded once per rendition, however many times AVPlayer asks. A failure is an
  /// empty WebVTT: the track stays silent rather than failing the whole stream.
  private func vtt(for language: String) async -> Data {
    let task = vttTasks.withLock { tasks -> Task<Data, Never> in
      if let running = tasks[language] { return running }
      let offer = offers.withLock { $0[language] }
      let mpegts = timing.withLock { $0?.mpegts } ?? 0
      let made = Task { () -> Data in
        guard let offer else { return Data("WEBVTT\n".utf8) }
        do {
          var text = await ExternalSubtitleCache.shared.text(for: offer)
          if text == nil {
            text = try await ExternalSubtitlesAccess.sources.download(offer.candidate, for: offer.query)
            if let text { await ExternalSubtitleCache.shared.store(text: text, for: offer) }
          }
          guard let text, let vtt = SubtitleText.webVTT(from: text, mpegts: mpegts) else {
            Logger.app.error("external subtitles: \(offer.candidate.provider.displayName, privacy: .public) file has no cues")
            return Data("WEBVTT\n".utf8)
          }
          Logger.app.info("external subtitles: \(language, privacy: .public) from \(offer.candidate.provider.displayName, privacy: .public) · \(offer.candidate.release, privacy: .public)")
          return Data(vtt.utf8)
        } catch {
          Logger.app.error("external subtitles: download failed (\(String(describing: error), privacy: .public))")
          return Data("WEBVTT\n".utf8)
        }
      }
      tasks[language] = made
      return made
    }
    return await task.value
  }

  // MARK: Stream timing

  /// The stream's length (the first variant's segments added up) and, for MPEG-TS, the
  /// first video timestamp, which cue 00:00 is laid on — a TS stream rarely starts at 0.
  static func probeTiming(master: String, baseURL: URL, session: URLSession) async -> (duration: Double, mpegts: Int)? {
    let lines = master.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    guard let infIndex = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }),
          let variantLine = lines[(infIndex + 1)...].first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
          let variantURL = URL(string: variantLine, relativeTo: baseURL)?.absoluteURL,
          let (data, _) = try? await session.data(from: variantURL),
          let playlist = String(data: data, encoding: .utf8) else { return nil }
    let media = playlist.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    let duration = media.reduce(0.0) { sum, line in
      guard line.hasPrefix("#EXTINF:") else { return sum }
      let value = line.dropFirst("#EXTINF:".count).split(separator: ",").first.flatMap { Double($0) } ?? 0
      return sum + value
    }
    guard duration > 0, duration.isFinite, duration <= 86_400 else { return nil }
    // fMP4 (EXT-X-MAP) carries its own timeline from zero here; TS is probed.
    guard !media.contains(where: { $0.hasPrefix("#EXT-X-MAP") }),
          let first = media.first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
          let segmentURL = URL(string: first, relativeTo: variantURL)?.absoluteURL else {
      return (duration, 0)
    }
    var request = URLRequest(url: segmentURL)
    request.setValue("bytes=0-37599", forHTTPHeaderField: "Range")
    request.timeoutInterval = 5
    guard let (head, _) = try? await session.data(for: request) else { return (duration, 0) }
    return (duration, firstVideoPTS(in: head) ?? 0)
  }

  /// The first PES timestamp of a video stream in MPEG-TS packets.
  static func firstVideoPTS(in data: Data) -> Int? {
    let bytes = [UInt8](data)
    var offset = 0
    while offset + 188 <= bytes.count {
      defer { offset += 188 }
      guard bytes[offset] == 0x47, bytes[offset + 1] & 0x40 != 0 else { continue }
      let control = (bytes[offset + 3] >> 4) & 0x3
      var payload = offset + 4
      if control == 2 { continue }
      if control == 3 { payload += 1 + Int(bytes[offset + 4]) }
      guard payload + 14 <= offset + 188,
            bytes[payload] == 0, bytes[payload + 1] == 0, bytes[payload + 2] == 1,
            (0xE0...0xEF).contains(bytes[payload + 3]),
            bytes[payload + 7] & 0x80 != 0 else { continue }
      let p = payload + 9
      let pts = (Int(bytes[p]) >> 1 & 0x07) << 30
        | Int(bytes[p + 1]) << 22
        | (Int(bytes[p + 2]) >> 1) << 15
        | Int(bytes[p + 3]) << 7
        | Int(bytes[p + 4]) >> 1
      return pts
    }
    return nil
  }

  /// `task`'s value, or nil once `seconds` pass, whichever comes first. Awaiting a task's
  /// value ignores cancellation, so a task group would wait for it anyway: a continuation
  /// resumed once by whoever is first does not. The search keeps running and its result
  /// stays cached for the next open.
  private static func value<T: Sendable>(of task: Task<T, Never>, within seconds: Double) async -> T? {
    let once = FirstAnswer<T?>()
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
      once.install(continuation)
      Task { once.resume(await task.value) }
      Task {
        try? await Task.sleep(for: .seconds(seconds))
        once.resume(nil)
      }
    }
  }
}

/// Resumes a continuation once, with whichever answer comes first.
private final class FirstAnswer<T: Sendable>: Sendable {
  private let state = Mutex<CheckedContinuation<T, Never>?>(nil)

  func install(_ continuation: CheckedContinuation<T, Never>) {
    state.withLock { $0 = continuation }
  }

  func resume(_ value: T) {
    let continuation = state.withLock { held -> CheckedContinuation<T, Never>? in
      defer { held = nil }
      return held
    }
    continuation?.resume(returning: value)
  }
}

// MARK: - Player

extension PlayerManager {

  /// A search for the viewer's subtitle languages, when a service is connected and this is
  /// a kino.pub film or episode. Nil otherwise: the master goes through untouched.
  @MainActor
  func makeExternalSubtitleInjection() -> ExternalSubtitleInjection? {
    guard watchMode == .media, ExternalSubtitlesAccess.isConfigured, !(playItem is ExternalVideo) else { return nil }
    let languages = Array(PlaybackLanguageList.languages(.subtitles)
      .map(SubtitleTracks.languageKey)
      .filter { !$0.isEmpty }
      .prefix(ExternalSubtitlesAccess.languageCount))
    guard !languages.isEmpty else { return nil }
    let duration = (playItem as? Episode).map { Double($0.duration) }.flatMap { $0 > 0 ? $0 : nil }
    return ExternalSubtitleInjection(languages: languages, fallbackDuration: duration) { [weak self] in
      await self?.externalSubtitleTarget()
    }
  }

  /// The title behind what plays, filled from one light details call when the item is thin
  /// (Continue Watching, search) — the same one skip times make, which the cache answers.
  @MainActor
  private func externalSubtitleTarget() async -> ExternalSubtitleTarget? {
    let playing = playItem
    let id = playing.metadata.id
    var title = (playing as? MediaItem) ?? AppContext.shared.localProgressStore.snapshot(for: id)
    if (title?.imdb ?? 0) <= 0 {
      title = try? await contentService.fetchDetails(for: String(id), excludeLinks: true).item
    }
    guard let enrichment = PlaybackMediaContext.enrichment(playing: playing, title: title, isTrailer: false) else {
      return nil
    }
    return await PlaybackMediaContext.subtitleTarget(for: enrichment, service: AppContext.shared.metadataService)
  }
}
