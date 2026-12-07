//
//  HLSAudioLabeler.swift
//  Piratic
//
//  Rewrites a kino.pub HLS master so audio renditions carry useful names.
//
//  **Behind `FeatureFlags.rewritesStreamTrackMenus`, off.** The player opens the CDN's
//  master untouched and AVKit names the tracks; everything below describes what happens
//  when the flag is on, and why it was built.
//
//  Two problems with the raw master. One: the CDN names renditions after the
//  track ("01. Многоголосый. Rezka (RUS)"), which reads as noise in the system
//  picker — the API already knows the dub kind and studio, so we stamp a clean
//  label in ("Русский ∙ Многоголосый, Rezka"). Two, the expensive one: the same
//  renditions are repeated once per video quality under per-quality GROUP-IDs
//  (audio1080 / audio720 / audio480). AVFoundation merges every audio group into
//  one selection group, so each track appears once per quality — identical rows,
//  and switching between the copies changes nothing. The rewrite drops a rendition
//  only when an earlier survivor carries the same NAME under a *different* group
//  (the per-quality copy) or the same NAME and URI (a literal repeat): a repeated
//  name within one group is a distinct track the CDN didn't name, and the API
//  match gives it a real one. Survivors move into one group, and every variant
//  stream is pointed at it.
//
//  Subtitle renditions get the same collapse (some items repeat them per quality too)
//  plus a clean label: the CDN's "RUS #01" / "ENG #04" names read as noise in the system
//  picker, and a name that *starts with the language code* makes AVKit's display-name
//  derivation strip it on some rows and keep it on others — the mixed "ENG #04 - English,
//  Russian, Russian" menu. There is no API label to match a subtitle against (the API's
//  list is lang + URL only), so the name is the language, with the forced kind spelled
//  out: "Русский", "Русский ∙ 2", "Русский (Forced)".
//
//  What we write arrives as the selection option's common-metadata title — read
//  it with `AVMediaSelectionOption.kinopubTrackName`, not `displayName`, which
//  discards it (see that property's note). Child playlist URIs are made absolute
//  because the rewritten master is served from memory, not from the CDN.
//
//  Delivery is `HLSMasterResourceLoader` below: AVPlayer requests the master
//  through a custom scheme, the loader fetches and rewrites it inline, and any
//  problem degrades to the CDN's own bytes. An earlier version wrote the
//  rewritten master to a `file://` temp path instead — AVFoundation never
//  finishes loading a file-URL master whose media is remote (the item just sits
//  in `.unknown`), which showed up as every film spinning forever while
//  trailers, which skip the rewrite, played fine.
//

import AVFoundation
import Foundation
import Synchronization
import KinoPubBackend
import PiraticLogging
import OSLog

enum HLSAudioLabeler {

  /// Older builds wrote rewritten masters under tmp and never deleted them.
  /// One sweep at launch clears whatever they left behind.
  static func removeLegacyTemporaryFiles() {
    try? FileManager.default.removeItem(at: legacyTemporaryDirectory)
  }

  static var legacyTemporaryDirectory: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("kinopub-hls", isDirectory: true)
  }

  /// Bytes still sitting in the legacy scratch directory — for the Settings storage screen.
  /// Normally 0: `removeLegacyTemporaryFiles()` already sweeps this at every launch.
  static var legacyTemporaryDirectorySize: Int64 {
    guard let enumerator = FileManager.default.enumerator(
      at: legacyTemporaryDirectory, includingPropertiesForKeys: [.fileSizeKey]
    ) else { return 0 }
    var total: Int64 = 0
    for case let url as URL in enumerator {
      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
      total += Int64(size ?? 0)
    }
    return total
  }

  /// Pure rewrite for tests: collapses per-quality audio and subtitle duplicates,
  /// replaces `NAME`s, absolute-izes relative URIs.
  static func rewrite(_ playlist: String,
                      baseURL: URL,
                      tracks: [AudioTrackInfo],
                      preferredLanguages: [String] = Locale.preferredLanguages) -> String {
    let lines = playlist.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let audioIndices = lines.indices.filter { isMedia(lines[$0], type: "AUDIO") }
    let subtitleIndices = lines.indices.filter { isMedia(lines[$0], type: "SUBTITLES") }
    guard !audioIndices.isEmpty || !subtitleIndices.isEmpty else {
      return absolutize(lines, baseURL: baseURL).joined(separator: "\n")
    }

    let audio = collapse(audioIndices, in: lines)
    let subtitles = collapse(subtitleIndices, in: lines)

    let (labels, matched) = labelsForKeepers(audio.keeperAttrs, tracks: tracks)
    let defaultKeeper = bestKeeper(matched: matched, preferredLanguages: preferredLanguages)
    let subLabels = subtitleLabels(for: subtitles.keeperAttrs)

    var audioKeeperPosition: [Int: Int] = [:]
    for (position, index) in audio.keepers.enumerated() { audioKeeperPosition[index] = position }
    var subtitleKeeperPosition: [Int: Int] = [:]
    for (position, index) in subtitles.keepers.enumerated() { subtitleKeeperPosition[index] = position }

    var out: [String] = []
    out.reserveCapacity(lines.count)
    for (index, line) in lines.enumerated() {
      if let position = audioKeeperPosition[index] {
        var line = line
        if let unifiedGroupID = audio.unifiedGroupID {
          line = replaceAttribute("GROUP-ID", with: unifiedGroupID, in: line)
        }
        line = replaceName(in: line, with: labels[position])
        if let defaultKeeper {
          line = setDefault(line, isDefault: position == defaultKeeper)
        }
        out.append(line)
      } else if let position = subtitleKeeperPosition[index] {
        var line = line
        if let unifiedGroupID = subtitles.unifiedGroupID {
          line = replaceAttribute("GROUP-ID", with: unifiedGroupID, in: line)
        }
        out.append(replaceName(in: line, with: subLabels[position]))
      } else if isMedia(line, type: "AUDIO") || isMedia(line, type: "SUBTITLES") {
        continue // per-quality copy of a keeper
      } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
        var line = line
        let attrs = attributes(in: line)
        if let unifiedGroupID = audio.unifiedGroupID,
           let group = attrs["AUDIO"],
           audio.groupIDs.contains(group) {
          line = replaceAttribute("AUDIO", with: unifiedGroupID, in: line)
        }
        if let unifiedGroupID = subtitles.unifiedGroupID,
           let group = attrs["SUBTITLES"],
           subtitles.groupIDs.contains(group) {
          line = replaceAttribute("SUBTITLES", with: unifiedGroupID, in: line)
        }
        out.append(line)
      } else {
        out.append(line)
      }
    }
    return absolutize(out, baseURL: baseURL).joined(separator: "\n")
  }

  /// Keep the first occurrence of each distinct NAME *across* groups — a repeat under
  /// another GROUP-ID is the per-quality copy of the same track. A repeated name
  /// within one group is NOT a copy: the CDN left two dubs unnamed, and the API match
  /// below gives each its real one (LostFilm next to Red Head Sound, say). A literal
  /// repeat — same NAME, same URI — is a duplicate wherever it sits. All survivors
  /// move into one group.
  private static func collapse(_ indices: [Int],
                               in lines: [String]) -> (keepers: [Int],
                                                       keeperAttrs: [[String: String]],
                                                       groupIDs: Set<String>,
                                                       unifiedGroupID: String?) {
    var keepers: [Int] = []
    var keeperAttrs: [[String: String]] = []
    var groupIDs: Set<String> = []
    var unifiedGroupID: String?
    for index in indices {
      let attrs = attributes(in: lines[index])
      if unifiedGroupID == nil { unifiedGroupID = attrs["GROUP-ID"] }
      if let group = attrs["GROUP-ID"] { groupIDs.insert(group) }
      let name = attrs["NAME"] ?? ""
      let isCopy = !name.isEmpty && keeperAttrs.contains { keeper in
        keeper["NAME"] == name
          && (keeper["GROUP-ID"] != attrs["GROUP-ID"] || keeper["URI"] == attrs["URI"])
      }
      if name.isEmpty || !isCopy {
        keepers.append(index)
        keeperAttrs.append(attrs)
      }
    }
    return (keepers, keeperAttrs, groupIDs, unifiedGroupID)
  }

  // MARK: - Track matching

  /// Matches surviving renditions to API tracks the way the player does when it gets the
  /// CDN's master untouched — `AudioRenditions.pairing(…, naming: .asDelivered)`: the
  /// leading number first ("01. …" ↔ `AudioTrackInfo.index` 1), then language in the
  /// site's own listing order. One set of rules for both. An unmatched survivor keeps its
  /// CDN name — "01. Многоголосый. Rezka (RUS)" says more than a bare language row.
  private static func labelsForKeepers(_ attrs: [[String: String]],
                                       tracks: [AudioTrackInfo]) -> (labels: [String], matched: [AudioTrackInfo?]) {
    let matched = AudioRenditions.pairing(attrs.map(ManifestAudioRendition.init),
                                          apiTracks: tracks,
                                          naming: .asDelivered)
    let labels: [String] = attrs.enumerated().map { index, attr in
      if let track = matched[index] { return AudioTracks.baseLabel(track) }
      if let name = attr["NAME"], !name.isEmpty { return name }
      if let language = attr["LANGUAGE"], !language.isEmpty { return LanguageNames.name(for: language) }
      return "Audio"
    }
    return (AudioTracks.uniquedHLSLabels(labels), matched)
  }

  /// An `#EXT-X-MEDIA:TYPE=AUDIO` line's attributes, seen the way `AudioRenditions` reads
  /// an `AVMediaSelectionOption`.
  private struct ManifestAudioRendition: AudioRendition {
    let renditionName: String
    let renditionLanguageCode: String
    let describesVideoForAccessibility: Bool

    init(_ attrs: [String: String]) {
      renditionName = attrs["NAME"] ?? ""
      renditionLanguageCode = attrs["LANGUAGE"] ?? ""
      describesVideoForAccessibility = (attrs["CHARACTERISTICS"] ?? "")
        .contains("public.accessibility.describes-video")
    }
  }

  // MARK: - DEFAULT pick

  private static func bestKeeper(matched: [AudioTrackInfo?], preferredLanguages: [String]) -> Int? {
    var bestIndex: Int?
    var bestKey: AudioTracks.SortKey?
    for (index, track) in matched.enumerated() {
      guard let track else { continue }
      let key = AudioTracks.sortKey(for: track, preferredLanguages: preferredLanguages)
      if bestKey == nil || key < bestKey! {
        bestKey = key
        bestIndex = index
      }
    }
    // No API match at all: the survivors kept their own DEFAULT flags, and the CDN's
    // pick beats a guess.
    return bestIndex
  }

  /// Subtitle labels: the API's subtitle list carries no titles to match against, so the
  /// name is the language itself, the forced kind spelled out, duplicates numbered —
  /// "Русский", "Русский ∙ 2", "Русский (Forced)". A rendition without a LANGUAGE keeps
  /// its CDN name rather than losing it.
  private static func subtitleLabels(for attrs: [[String: String]]) -> [String] {
    let labels: [String] = attrs.map { attr in
      let language = LanguageNames.name(for: attr["LANGUAGE"] ?? "")
      let base = language.isEmpty ? (attr["NAME"] ?? "Subtitles") : language
      guard attr["FORCED"] == "YES" else { return base }
      return "\(base) (\("Forced".localized))"
    }
    return AudioTracks.uniquedHLSLabels(labels)
  }

  // MARK: - Line surgery

  private static func isMedia(_ line: String, type: String) -> Bool {
    attributes(in: line)["TYPE"] == type
  }

  /// Attribute dictionary of an `#EXT-X-MEDIA:` or `#EXT-X-STREAM-INF:` line —
  /// empty for anything else.
  private static func attributes(in line: String) -> [String: String] {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    for prefix in ["#EXT-X-MEDIA:", "#EXT-X-STREAM-INF:"] {
      if trimmed.hasPrefix(prefix) {
        return HLSManifestParser.attributes(in: String(trimmed.dropFirst(prefix.count)))
      }
    }
    return [:]
  }

  private static func replaceAttribute(_ key: String, with value: String, in line: String) -> String {
    if let range = line.range(of: "\(key)=\"[^\"]*\"", options: .regularExpression) {
      return line.replacingCharacters(in: range, with: "\(key)=\"\(value)\"")
    }
    return line
  }

  static func replaceName(in line: String, with name: String) -> String {
    let escaped = name
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    if let range = line.range(of: #"NAME="[^"]*""#, options: .regularExpression) {
      return line.replacingCharacters(in: range, with: "NAME=\"\(escaped)\"")
    }
    if let typeRange = line.range(of: "TYPE=AUDIO") {
      var out = line
      out.insert(contentsOf: ",NAME=\"\(escaped)\"", at: typeRange.upperBound)
      return out
    }
    return line + ",NAME=\"\(escaped)\""
  }

  static func setDefault(_ line: String, isDefault: Bool) -> String {
    let value = isDefault ? "YES" : "NO"
    if let range = line.range(of: #"DEFAULT=(YES|NO)"#, options: .regularExpression) {
      return line.replacingCharacters(in: range, with: "DEFAULT=\(value)")
    }
    return line + ",DEFAULT=\(value)"
  }

  /// Relative URIs made absolute and nothing else: what a master served from memory needs
  /// when the relabel is off and only external subtitles are added.
  static func absolutized(_ playlist: String, baseURL: URL) -> String {
    absolutize(playlist.split(separator: "\n", omittingEmptySubsequences: false).map(String.init),
               baseURL: baseURL).joined(separator: "\n")
  }

  private static func absolutize(_ lines: [String], baseURL: URL) -> [String] {
    var previousWasStreamInf = false
    return lines.map { line in
      defer {
        previousWasStreamInf = line.trimmingCharacters(in: .whitespaces).hasPrefix("#EXT-X-STREAM-INF:")
      }

      if previousWasStreamInf, !line.isEmpty, !line.hasPrefix("#") {
        return absoluteURL(line, base: baseURL)
      }
      if line.contains("URI=\"") {
        return replaceURI(in: line, base: baseURL)
      }
      return line
    }
  }

  private static func replaceURI(in line: String, base: URL) -> String {
    guard let regex = try? NSRegularExpression(pattern: #"URI="([^"]+)""#) else { return line }
    let ns = line as NSString
    guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
          match.numberOfRanges > 1,
          let uriRange = Range(match.range(at: 1), in: line) else { return line }
    let uri = String(line[uriRange])
    return line.replacingCharacters(in: uriRange, with: absoluteURL(uri, base: base))
  }

  private static func absoluteURL(_ string: String, base: URL) -> String {
    if let url = URL(string: string), url.scheme != nil { return url.absoluteString }
    return URL(string: string, relativeTo: base)?.absoluteString ?? string
  }

}

/// Feeds AVPlayer the relabeled master playlist without ever gating playback on it.
///
/// The player is pointed at the master URL with a custom scheme, which routes the
/// request here; the loader fetches the real playlist, relabels the audio and subtitle
/// names, and answers from memory. Everything inside the playlist is absolute `https`,
/// so all child playlists and segments load straight from the CDN — this delegate sees
/// exactly one request. A payload that can't be rewritten is passed through untouched
/// (worst case the pickers show the CDN's plain names), and a fetch failure fails the
/// player item so the screen shows an error instead of an endless spinner.
final class HLSMasterResourceLoader: NSObject, AVAssetResourceLoaderDelegate, Sendable {

  static let scheme = "piratic-hls"

  private let remote: URL
  private let tracks: [AudioTrackInfo]
  private let session: URLSession
  private let userAgent: String?
  /// Replaces the audio relabel for a master that is not kino.pub's (YouTube's codec filter).
  private let transform: (@Sendable (String, URL) -> String)?
  /// `FeatureFlags.rewritesStreamTrackMenus`: rename and collapse the tracks. Off, the
  /// master is only made absolute — it comes through here for the external subtitles.
  private let relabels: Bool
  /// Subtitles from OpenSubtitles / SubDL / SubSource for languages the master lacks; their
  /// playlists and segments are answered by this loader too.
  private let subtitles: ExternalSubtitleInjection?
  /// A concert's songs as the stream's chapters (iPhone, iPad, Mac); their JSON is answered
  /// by this loader too.
  private let chapters: HLSChapters?

  /// The master this loader serves names chapters: load them before the item is made.
  var carriesChapters: Bool { chapters != nil }

  init(remote: URL, tracks: [AudioTrackInfo], userAgent: String? = nil,
       relabels: Bool = true, subtitles: ExternalSubtitleInjection? = nil,
       chapters: HLSChapters? = nil,
       transform: (@Sendable (String, URL) -> String)? = nil) {
    self.remote = remote
    self.chapters = chapters
    self.tracks = tracks
    self.userAgent = userAgent
    self.relabels = relabels
    self.subtitles = subtitles
    self.transform = transform
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    // An overall cap too: a CDN that answers and then trickles never trips the
    // per-request (inactivity) timeout, and the fetch outlives the prepare watchdog.
    configuration.timeoutIntervalForResource = 30
    self.session = URLSession(configuration: configuration)
  }

  /// The master URL with our scheme swapped in, so AVPlayer routes its request here.
  static func maskedURL(for remote: URL) -> URL? {
    var components = URLComponents(url: remote, resolvingAgainstBaseURL: false)
    components?.scheme = scheme
    return components?.url
  }

  func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                      shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
    Task { [weak self] in
      await self?.serve(loadingRequest)
    }
    return true
  }

  private func serve(_ request: AVAssetResourceLoadingRequest) async {
    if let chapters, let url = request.request.url, chapters.handles(url) {
      Self.respond(request, with: chapters.json, contentType: "public.json")
      Logger.app.debug("HLS chapters served: \(chapters.chapters.count)")
      return
    }
    if let subtitles, let url = request.request.url, subtitles.handles(url) {
      let (body, type) = await subtitles.response(for: url)
      Self.respond(request, with: body, contentType: type)
      return
    }
    // Both ends are logged: a hung load is otherwise indistinguishable from a slow one
    // in the diagnostics log — the prepare watchdog fires with no trace of where it stopped.
    Logger.app.debug("HLS master fetch started: \(self.remote.lastPathComponent)")
    do {
      var fetch = URLRequest(url: remote)
      if let userAgent { fetch.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
      let (data, response) = try await session.data(for: fetch)
      if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw URLError(.badServerResponse)
      }
      var body = relabeledIfPossible(data)
      if let subtitles, let text = String(data: body, encoding: .utf8), text.contains("#EXT-X-STREAM-INF") {
        body = Data(await subtitles.augment(text, baseURL: remote, session: session).utf8)
      }
      if let chapters, let text = String(data: body, encoding: .utf8), text.contains("#EXT-X-STREAM-INF") {
        body = Data(chapters.augment(text).utf8)
      }
      request.contentInformationRequest?.contentType = "public.m3u8-playlist"
      request.contentInformationRequest?.contentLength = Int64(body.count)
      request.contentInformationRequest?.isByteRangeAccessSupported = false
      request.dataRequest?.respond(with: body)
      request.finishLoading()
      Logger.app.debug("HLS master served: \(body.count) bytes")
    } catch {
      Logger.app.error("HLS master fetch failed, failing the item: \(error.localizedDescription)")
      recordFailure("master fetch failed: \(error.localizedDescription)")
      request.finishLoading(with: error)
    }
  }

  /// Why this loader failed the item, if it did. A custom-scheme asset has no fallback of
  /// its own, so the player reads this, says it in the log and retries on the plain URL
  /// (`PlayerManager.fallBackWithoutMasterRewrite`) — the idea is Rivulet's
  /// `HLSManifestEnricher`, which does the same for its Plex master.
  var lastFailure: String? { failure.withLock { $0 } }

  private let failure = Mutex<String?>(nil)

  private func recordFailure(_ reason: String) {
    failure.withLock { $0 = reason }
  }

  private func relabeledIfPossible(_ data: Data) -> Data {
    // No API tracks is not a pass-through: the per-quality group collapse below is
    // what keeps the system Audio picker from listing every track three times.
    guard let text = String(data: data, encoding: .utf8),
          text.contains("#EXTM3U") else { return data }
    if let transform { return Data(transform(text, remote).utf8) }
    guard relabels else { return Data(HLSAudioLabeler.absolutized(text, baseURL: remote).utf8) }
    return Data(HLSAudioLabeler.rewrite(text, baseURL: remote, tracks: tracks).utf8)
  }

  /// A whole small file, or the byte range AVFoundation asked for.
  private static func respond(_ request: AVAssetResourceLoadingRequest, with body: Data, contentType: String) {
    request.contentInformationRequest?.contentType = contentType
    request.contentInformationRequest?.contentLength = Int64(body.count)
    request.contentInformationRequest?.isByteRangeAccessSupported = true
    if let dataRequest = request.dataRequest {
      let start = min(Int(dataRequest.requestedOffset), body.count)
      let end = dataRequest.requestsAllDataToEndOfResource
        ? body.count : start + min(body.count - start, max(0, dataRequest.requestedLength))
      dataRequest.respond(with: body.subdata(in: start..<end))
    }
    request.finishLoading()
  }
}

/// A concert's songs as the stream's own chapters on iPhone, iPad and the Mac — the list
/// button next to Subtitles and Audio in the system player (Apple TV app's Chapters;
/// Sasha, 2026-12-06: «такие категории для chapters… песни в концерте»).
///
/// Why through the master: `AVPlayerItem.navigationMarkerGroups` is tvOS only (tvOS sets
/// it, `PlayerManager.applySetlistChapters`). Elsewhere AVKit draws the chapters an asset
/// carries itself, and an HLS stream carries them as Apple's JSON chapters: a
/// `#EXT-X-SESSION-DATA:DATA-ID="com.apple.hls.chapters"` line in the master pointing at a
/// JSON list (HLS Authoring Specification for Apple devices). `HLSMasterResourceLoader`
/// adds that line and answers the JSON from memory on its own scheme; the pictures are
/// kino.pub's frames at each song (`KinoPubFrame`), loaded by AVKit straight from the CDN.
struct HLSChapters: Sendable {
  struct Chapter: Sendable, Hashable {
    let title: String
    let start: TimeInterval
    let image: URL?
  }

  static let dataID = "com.apple.hls.chapters"
  static let host = "chapters"
  /// The frame asked of the CDN, 16:9 — about the Apple TV app's chapter thumbnails at 2×.
  static let imageWidth = 480
  static let imageHeight = 270

  let chapters: [Chapter]
  private let token = UUID().uuidString

  init?(chapters: [Chapter]) {
    guard chapters.count >= 2 else { return nil }
    self.chapters = chapters
  }

  var url: URL { URL(string: "\(HLSMasterResourceLoader.scheme)://\(Self.host)/\(token).json")! }

  func handles(_ url: URL) -> Bool {
    url.host() == Self.host && url.lastPathComponent == "\(token).json"
  }

  /// The master with the chapters line after `#EXTM3U`. A master that already names its
  /// own chapters keeps them.
  func augment(_ master: String) -> String {
    guard !master.contains(Self.dataID) else { return master }
    var lines = master.components(separatedBy: "\n")
    guard let head = lines.firstIndex(where: { $0.hasPrefix("#EXTM3U") }) else { return master }
    lines.insert("#EXT-X-SESSION-DATA:DATA-ID=\"\(Self.dataID)\",URI=\"\(url.absoluteString)\"", at: head + 1)
    return lines.joined(separator: "\n")
  }

  /// The JSON list. Each title goes under `und` and the viewer's own languages too, so
  /// AVKit's best-matching-language pick finds it whatever it asks for.
  var json: Data {
    let languages = Self.titleLanguages
    let entries = chapters.enumerated().map { index, chapter in
      Entry(chapter: index + 1,
            startTime: chapter.start,
            titles: languages.map { Entry.Title(language: $0, title: chapter.title) },
            images: chapter.image.map {
              [Entry.Image(imageCategory: "chapter", pixelWidth: Self.imageWidth,
                           pixelHeight: Self.imageHeight, url: $0.absoluteString)]
            })
    }
    return (try? JSONEncoder().encode(entries)) ?? Data("[]".utf8)
  }

  private static var titleLanguages: [String] {
    var languages = ["und"]
    for identifier in Locale.preferredLanguages.prefix(2) + ["en"] {
      guard let code = Locale(identifier: identifier).language.languageCode?.identifier,
            !languages.contains(code) else { continue }
      languages.append(code)
    }
    return languages
  }

  private struct Entry: Encodable {
    struct Title: Encodable {
      let language: String
      let title: String
    }

    struct Image: Encodable {
      let imageCategory: String
      let pixelWidth: Int
      let pixelHeight: Int
      let url: String

      enum CodingKeys: String, CodingKey {
        case imageCategory = "image-category"
        case pixelWidth = "pixel-width"
        case pixelHeight = "pixel-height"
        case url
      }
    }

    let chapter: Int
    let startTime: TimeInterval
    let titles: [Title]
    let images: [Image]?

    enum CodingKeys: String, CodingKey {
      case chapter
      case startTime = "start-time"
      case titles, images
    }
  }
}
