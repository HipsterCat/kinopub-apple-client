//
//  XMLTVGuide.swift
//  Piratic
//
//  The schedule a viewer's own playlist comes with: an XMLTV file (`<channel>` then
//  `<programme start stop channel>`), often gzipped and tens of megabytes. It is downloaded
//  to a file, inflated as a stream and read by `XMLParser` from a stream, keeping only the
//  playlist's channels and the hours around now — the whole feed never sits in memory.
//  kino.pub's channels keep their own guides (`EPGServiceImpl`); this is the playlist's.
//

import Compression
import Foundation
import PiraticLogging
import OSLog

enum XMLTVGuide {
  /// One playlist channel to find in the guide: its `tvg-id`, and the names it may go by.
  struct Wanted: Sendable {
    let channelID: Int
    let guideID: String?
    let names: [String]
  }

  /// How far back and ahead programmes are kept.
  static let window: (before: TimeInterval, after: TimeInterval) = (6 * 3600, 36 * 3600)

  /// Downloads `url` and returns each wanted channel's programmes, by `Wanted.channelID`,
  /// in start order.
  static func schedules(from url: URL, for wanted: [Wanted], now: Date = Date()) async throws -> [Int: [EPGProgram]] {
    var request = URLRequest(url: url)
    request.timeoutInterval = 60
    let activity = NetworkActivity.begin(request)
    defer { NetworkActivity.end(activity) }
    let (file, response) = try await URLSession.shared.download(for: request)
    defer { try? FileManager.default.removeItem(at: file) }
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      throw URLError(.badServerResponse)
    }
    return try await Task.detached(priority: .utility) {
      let xml = try inflatedIfGzipped(file)
      defer { if xml != file { try? FileManager.default.removeItem(at: xml) } }
      return try parse(fileURL: xml, wanted: wanted, now: now)
    }.value
  }

  // MARK: - Parse

  static func parse(fileURL: URL, wanted: [Wanted], now: Date) throws -> [Int: [EPGProgram]] {
    guard let stream = InputStream(url: fileURL) else { throw URLError(.cannotOpenFile) }
    return try parse(stream: stream, wanted: wanted, now: now)
  }

  static func parse(data: Data, wanted: [Wanted], now: Date) throws -> [Int: [EPGProgram]] {
    try parse(stream: InputStream(data: data), wanted: wanted, now: now)
  }

  private static func parse(stream: InputStream, wanted: [Wanted], now: Date) throws -> [Int: [EPGProgram]] {
    let reader = Reader(wanted: wanted, from: now - window.before, to: now + window.after)
    let parser = XMLParser(stream: stream)
    parser.delegate = reader
    parser.shouldResolveExternalEntities = false
    if !parser.parse(), reader.programmes.isEmpty {
      throw parser.parserError ?? URLError(.cannotParseResponse)
    }
    return reader.programmes.mapValues { $0.sorted { $0.start < $1.start } }
  }

  /// Lowercased, without spaces, punctuation or a trailing « HD»: how a playlist's name
  /// and a guide's display name are compared when the playlist has no `tvg-id`.
  static func normalized(_ name: String) -> String {
    var value = name.lowercased()
    for suffix in [" hd", " fhd", " uhd", " 4k", " sd", " orig"] where value.hasSuffix(suffix) {
      value.removeLast(suffix.count)
    }
    return String(value.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
  }

  /// `20261204190000 +0300`: XMLTV's time, the offset optional (UTC without it).
  static func date(_ text: String) -> Date? {
    let digits = Array(text.prefix(14))
    guard digits.count >= 12, digits.allSatisfy(\.isNumber) else { return nil }
    func number(_ from: Int, _ length: Int) -> Int { Int(String(digits[from..<min(from + length, digits.count)])) ?? 0 }
    var components = DateComponents()
    components.year = number(0, 4)
    components.month = number(4, 2)
    components.day = number(6, 2)
    components.hour = number(8, 2)
    components.minute = number(10, 2)
    components.second = digits.count >= 14 ? number(12, 2) : 0
    var offset = 0
    let rest = text.dropFirst(14).trimmingCharacters(in: .whitespaces)
    if let sign = rest.first, sign == "+" || sign == "-", rest.count >= 5,
       let hours = Int(rest.dropFirst().prefix(2)), let minutes = Int(rest.dropFirst(3).prefix(2)) {
      offset = (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: offset) ?? .gmt
    return calendar.date(from: components)
  }

  private final class Reader: NSObject, XMLParserDelegate {
    private var byGuideID: [String: [Int]] = [:]
    private var byName: [String: [Int]] = [:]
    /// Guide channel id → our channel ids, settled as `<channel>` elements are read.
    private var matched: [String: [Int]] = [:]
    /// Our channels' own tvg-id, and those the guide lists under it: such a channel takes
    /// no other guide channel by name (`news-west` named «News» for `news-east`). A tvg-id
    /// the guide does not have still falls back to the name.
    private var explicitID: [Int: String] = [:]
    private var foundByID = Set<Int>()
    private let from: Date
    private let to: Date
    private(set) var programmes: [Int: [EPGProgram]] = [:]

    private var channelID: String?
    private var channelNames: [String] = []
    private var programme: (targets: [Int], start: Date, stop: Date)?
    private var title = ""
    private var desc = ""
    private var icon: String?
    private var text = ""
    private var element = ""

    init(wanted: [Wanted], from: Date, to: Date) {
      for entry in wanted {
        if let id = entry.guideID?.lowercased(), !id.isEmpty {
          byGuideID[id, default: []].append(entry.channelID)
          explicitID[entry.channelID] = id
        }
        for name in entry.names {
          let key = XMLTVGuide.normalized(name)
          if !key.isEmpty { byName[key, default: []].append(entry.channelID) }
        }
      }
      self.from = from
      self.to = to
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
      element = elementName
      text = ""
      switch elementName {
      case "channel":
        channelID = attributes["id"]
        channelNames = []
      case "programme":
        guard let id = attributes["channel"],
              let targets = targets(for: id), !targets.isEmpty,
              let start = attributes["start"].flatMap(XMLTVGuide.date),
              let stop = attributes["stop"].flatMap(XMLTVGuide.date),
              stop > from, start < to, stop > start else {
          programme = nil
          return
        }
        programme = (targets, start, stop)
        title = ""
        desc = ""
        icon = nil
      case "icon":
        if programme != nil, icon == nil { icon = attributes["src"] }
      default:
        break
      }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
      if channelID != nil || programme != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
      let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
      text = ""
      switch elementName {
      case "display-name" where channelID != nil:
        if !value.isEmpty { channelNames.append(value) }
      case "channel":
        if let id = channelID { settle(id) }
        channelID = nil
      case "title" where programme != nil:
        if title.isEmpty { title = value }
      case "desc" where programme != nil:
        if desc.isEmpty { desc = value }
      case "programme":
        guard let current = programme, !title.isEmpty else { programme = nil; return }
        let image = icon.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        let entry = EPGProgram(title: title, start: current.start, stop: current.stop,
                               image: nil, live: nil, summary: desc.isEmpty ? nil : desc,
                               picture: image)
        for target in current.targets { programmes[target, default: []].append(entry) }
        programme = nil
      default:
        break
      }
    }

    private func settle(_ id: String) {
      var targets = byGuideID[id.lowercased()] ?? []
      foundByID.formUnion(targets)
      for name in channelNames {
        targets += byName[XMLTVGuide.normalized(name)] ?? []
      }
      targets += byName[XMLTVGuide.normalized(id)] ?? []
      if !targets.isEmpty { matched[id] = Array(Set(targets)) }
    }

    /// A guide that lists programmes before (or without) its channels still matches by id.
    private func targets(for id: String) -> [Int]? {
      let key = id.lowercased()
      let found: [Int]
      if let settled = matched[id] {
        found = settled
      } else if let direct = byGuideID[key] ?? byName[XMLTVGuide.normalized(id)] {
        matched[id] = direct
        found = direct
      } else {
        return nil
      }
      return found.filter { explicitID[$0] == nil || explicitID[$0] == key || !foundByID.contains($0) }
    }
  }

  // MARK: - gzip

  /// A `.xml.gz` (or any gzip answer the server did not decode) inflated beside it; the
  /// file itself when it is not gzip.
  static func inflatedIfGzipped(_ file: URL) throws -> URL {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    let head = try handle.read(upToCount: 64 * 1024) ?? Data()
    guard head.count > 18, head[head.startIndex] == 0x1f, head[head.startIndex + 1] == 0x8b,
          head[head.startIndex + 2] == 8 else { return file }
    let bytes = [UInt8](head)
    let flags = bytes[3]
    var offset = 10
    if flags & 0x04 != 0, bytes.count > offset + 2 {
      offset += 2 + Int(bytes[offset]) + Int(bytes[offset + 1]) << 8
    }
    if flags & 0x08 != 0 { while offset < bytes.count, bytes[offset] != 0 { offset += 1 }; offset += 1 }
    if flags & 0x10 != 0 { while offset < bytes.count, bytes[offset] != 0 { offset += 1 }; offset += 1 }
    if flags & 0x02 != 0 { offset += 2 }
    guard offset < bytes.count else { throw URLError(.cannotDecodeContentData) }

    let out = file.deletingLastPathComponent()
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("xml")
    FileManager.default.createFile(atPath: out.path, contents: nil)
    let writer = try FileHandle(forWritingTo: out)
    defer { try? writer.close() }
    // Apple's `.zlib` is raw deflate: the gzip header is skipped above; the 8-byte trailer
    // comes after the deflate stream's last block and is not read.
    let filter = try OutputFilter(.decompress, using: .zlib) { chunk in
      if let chunk { try writer.write(contentsOf: chunk) }
    }
    try handle.seek(toOffset: UInt64(offset))
    while true {
      let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
      if chunk.isEmpty { break }
      do {
        try filter.write(chunk)
      } catch {
        // The trailer after the final block: what was inflated is the whole document.
        break
      }
    }
    try? filter.finalize()
    return out
  }
}
