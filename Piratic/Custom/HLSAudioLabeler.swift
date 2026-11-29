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

  init(remote: URL, tracks: [AudioTrackInfo]) {
    self.remote = remote
    self.tracks = tracks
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
    // Both ends are logged: a hung load is otherwise indistinguishable from a slow one
    // in the diagnostics log — the prepare watchdog fires with no trace of where it stopped.
    Logger.app.debug("HLS master fetch started: \(self.remote.lastPathComponent)")
    do {
      let (data, response) = try await session.data(from: remote)
      if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw URLError(.badServerResponse)
      }
      let body = relabeledIfPossible(data)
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
    return Data(HLSAudioLabeler.rewrite(text, baseURL: remote, tracks: tracks).utf8)
  }
}

// MARK: - Progressive MP4

/// Names the dubs of kino.pub's progressive MP4 (`files[].url.http`, the delivery fallback
/// when the manifest host is blocked) in the system Audio menu. The MP4 carries every dub,
/// but its tracks have only a language and an ISO `udta/name` AVFoundation ignores, so the
/// menu read "Русский, Русский, Русский".
///
/// How, measured on macOS 27.3 against a real 1080p file (2026-11-29):
/// - `AVMutableMovie(url:)` never loads an http URL, and an `AVMutableComposition` has no
///   `.audible` group at all. What works is an empty `AVMutableMovie` filled with
///   `insertTimeRange(copySampleData: false)` from the remote `AVURLAsset`: a reference
///   movie whose samples still stream from the CDN. Building it reads the MP4's header —
///   9–24 s, about what the plain asset takes to `readyToPlay` — and the item made from it
///   is ready in under half a second.
/// - The name goes in as `quickTimeUserDataTrackName` (udta `tnam`); a common title alone
///   is dropped. Its locale must be the interface language, or the system ignores it.
/// - The system always finishes the name with the language («… — русский», plus
///   "Dolby Digital" for AC-3), so the title is `AudioTracks.kindAndStudioLabel`, not
///   `baseLabel`.
enum ProgressiveAudioNaming {

  /// One title per MP4 audio track, in track order, nil for a track left as it is. The
  /// tracks are the API's `audios[]` rows in `index` order — kino.pub muxes them that way;
  /// a count or a language that does not line up means the pairing is not trusted at all.
  static func titles(trackLanguages: [String], tracks: [AudioTrackInfo]) -> [String?]? {
    let rows = tracks.sorted { $0.index < $1.index }
    guard !rows.isEmpty, rows.count == trackLanguages.count else { return nil }
    for (language, row) in zip(trackLanguages, rows) where !sameLanguage(language, row.lang) {
      return nil
    }
    // Two rows of one studio differ only by codec, and the system already adds
    // "Dolby Digital" to the AC-3 one; any other repeat gets a number.
    let keys = rows.map { row in
      AudioTracks.kindAndStudioLabel(row).map { "\($0)|\(isAC3(row.codec))" }
    }
    var totals: [String: Int] = [:]
    for key in keys.compactMap({ $0 }) { totals[key, default: 0] += 1 }
    var seen: [String: Int] = [:]
    return zip(rows, keys).map { row, key in
      guard let key, let title = AudioTracks.kindAndStudioLabel(row) else { return nil }
      guard totals[key, default: 0] > 1 else { return title }
      let n = seen[key, default: 0] + 1
      seen[key] = n
      return n == 1 ? title : "\(title) ∙ \(n)"
    }
  }

  /// "rus" and "ru" are one language; an untagged side matches anything.
  static func sameLanguage(_ a: String, _ b: String) -> Bool {
    func code(_ tag: String) -> String? {
      let tag = tag.trimmingCharacters(in: .whitespaces).lowercased()
      guard !tag.isEmpty, tag != "und" else { return nil }
      return Locale.Language(identifier: tag).languageCode?.identifier(.alpha2) ?? tag
    }
    guard let left = code(a), let right = code(b) else { return true }
    return left == right
  }

  private static func isAC3(_ codec: String) -> Bool {
    let codec = codec.lowercased()
    return codec.contains("ac3") || codec.contains("ac-3")
  }

#if !os(tvOS)
  /// The reference movie for `url` with its audio tracks titled from `tracks`, or nil when
  /// it could not be built — the caller plays the plain asset then. Runs off the main
  /// actor: the insert blocks while the header is read. Not on tvOS: the whole `AVMovie`
  /// family is `API_UNAVAILABLE(tvos)`, so the TV plays the plain MP4 with language-only
  /// names.
  static func namedMovie(for url: URL, tracks: [AudioTrackInfo],
                         locale: Locale = .current) async -> AVAsset? {
    let built = await Task.detached(priority: .userInitiated) { () -> UncheckedAsset? in
      do {
        let source = AVURLAsset(url: url)
        let duration = try await source.load(.duration)
        let movie = try AVMutableMovie(settingsFrom: nil, options: nil)
        try movie.insertTimeRange(CMTimeRange(start: .zero, duration: duration),
                                  of: source, at: .zero, copySampleData: false)
        let audio = movie.tracks(withMediaType: .audio).sorted { $0.trackID < $1.trackID }
        let titles = Self.titles(trackLanguages: audio.map { $0.languageCode ?? "" },
                                 tracks: tracks)
        if let titles {
          for (track, title) in zip(audio, titles) {
            guard let title else { continue }
            let item = AVMutableMetadataItem()
            item.identifier = .quickTimeUserDataTrackName
            item.value = title as NSString
            item.locale = locale
            track.metadata = [item]
          }
        }
        Logger.app.info(
          "tracks · mp4 reference movie: \(audio.count) audio, named=\(titles != nil, privacy: .public)"
        )
        return UncheckedAsset(asset: movie)
      } catch {
        Logger.app.error("tracks · mp4 reference movie failed: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }.value
    return built?.asset
  }

  /// An asset built on one task and handed to the main actor, never touched by both.
  private struct UncheckedAsset: @unchecked Sendable {
    let asset: AVAsset
  }
#endif
}
