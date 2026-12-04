//
//  M3UPlaylist.swift
//  Piratic
//
//  The viewer's own IPTV playlist: an extended M3U (`#EXTM3U` / `#EXTINF`), the format every
//  IPTV provider and Threadfin/xTeVe-style proxy hands out. Read the way Rivulet and strimr
//  read it (studied 2026-12-04; their code is PolyForm / GPL, so this is our own):
//  attributes before the first unquoted comma, the name after it, the stream on the next
//  non-directive line. Russian playlists still come in Windows-1251 now and then.
//

import Foundation

struct M3UPlaylist: Equatable, Sendable {
  struct Entry: Equatable, Sendable {
    /// `tvg-id`: the channel's id in the XMLTV guide.
    var guideID: String?
    /// `tvg-name`: the guide's display name, when it differs from the shown name.
    var guideName: String?
    var logo: String?
    /// `group-title` or the `#EXTGRP` line before the entry.
    var group: String?
    var number: Int?
    var name: String
    var stream: String
  }

  /// `url-tvg` / `x-tvg-url` in the header: the guide the playlist names for itself. Several
  /// may be listed, comma-separated.
  var guideURLs: [URL]
  var entries: [Entry]

  enum ParseError: LocalizedError {
    case notAPlaylist

    var errorDescription: String? { "TVSource_Error_NotPlaylist".localized }
  }

  static func decode(_ data: Data) throws -> M3UPlaylist {
    let text = String(data: data, encoding: .utf8)
      ?? String(data: data, encoding: .windowsCP1251)
      ?? String(decoding: data, as: UTF8.self)
    return try parse(text)
  }

  static func parse(_ text: String) throws -> M3UPlaylist {
    var guideURLs: [URL] = []
    var entries: [Entry] = []
    var pending: (attributes: [String: String], name: String)?
    var pendingGroup: String?
    var sawPlaylistLine = false

    for rawLine in text.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
        .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
      guard !line.isEmpty else { continue }
      let upper = line.uppercased()
      if upper.hasPrefix("#EXTM3U") {
        sawPlaylistLine = true
        let attributes = Self.attributes(in: String(line.dropFirst("#EXTM3U".count)))
        for key in ["url-tvg", "x-tvg-url", "tvg-url"] {
          guard let value = attributes[key] else { continue }
          guideURLs += value.split(separator: ",")
            .compactMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
            .filter { ["http", "https"].contains($0.scheme?.lowercased()) }
        }
      } else if upper.hasPrefix("#EXTINF:") {
        sawPlaylistLine = true
        let body = String(line.dropFirst("#EXTINF:".count))
        let split = Self.nameComma(in: body)
        let head = split.map { String(body[..<$0]) } ?? body
        let name = split.map { String(body[body.index(after: $0)...]) } ?? ""
        pending = (Self.attributes(in: head), name.trimmingCharacters(in: .whitespaces))
      } else if upper.hasPrefix("#EXTGRP:") {
        pendingGroup = String(line.dropFirst("#EXTGRP:".count)).trimmingCharacters(in: .whitespaces)
      } else if line.hasPrefix("#") {
        continue
      } else if let current = pending {
        guard let url = URL(string: line), let scheme = url.scheme?.lowercased(),
              ["http", "https", "rtmp", "rtsp"].contains(scheme) else {
          pending = nil
          continue
        }
        let attributes = current.attributes
        let shownName = Self.cleanName(current.name.isEmpty ? (attributes["tvg-name"] ?? url.lastPathComponent) : current.name)
        entries.append(Entry(
          guideID: attributes["tvg-id"].nonEmpty,
          guideName: attributes["tvg-name"].nonEmpty,
          logo: attributes["tvg-logo"].nonEmpty,
          group: attributes["group-title"].nonEmpty ?? pendingGroup.nonEmpty,
          number: (attributes["tvg-chno"] ?? attributes["channel-number"]).flatMap { Int($0) },
          name: shownName,
          stream: line))
        pending = nil
        pendingGroup = nil
      }
    }
    guard sawPlaylistLine || !entries.isEmpty else { throw ParseError.notAPlaylist }
    return M3UPlaylist(guideURLs: guideURLs, entries: entries)
  }

  /// The name without list marks such as Free-TV's Ⓢ (geo-blocked), Ⓨ, Ⓣ — circled
  /// letters that say something about the stream, not the channel.
  static func cleanName(_ name: String) -> String {
    let kept = name.unicodeScalars.filter { !(0x24B6...0x24E9).contains($0.value) }
    let cleaned = String(String.UnicodeScalarView(kept))
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return cleaned.isEmpty ? name : cleaned
  }

  /// `key="value"`, `key='value'` or `key=value` pairs, keys lowercased.
  static func attributes(in text: String) -> [String: String] {
    var result: [String: String] = [:]
    var index = text.startIndex
    while index < text.endIndex {
      while index < text.endIndex, text[index] == " " || text[index] == "\t" { index = text.index(after: index) }
      let keyStart = index
      while index < text.endIndex, text[index] != "=", text[index] != " " { index = text.index(after: index) }
      let key = text[keyStart..<index].lowercased()
      guard index < text.endIndex, text[index] == "=" else {
        if index < text.endIndex { index = text.index(after: index) }
        continue
      }
      index = text.index(after: index)
      var value = ""
      if index < text.endIndex, text[index] == "\"" || text[index] == "'" {
        let quote = text[index]
        index = text.index(after: index)
        let valueStart = index
        while index < text.endIndex, text[index] != quote { index = text.index(after: index) }
        value = String(text[valueStart..<index])
        if index < text.endIndex { index = text.index(after: index) }
      } else {
        let valueStart = index
        while index < text.endIndex, text[index] != " " { index = text.index(after: index) }
        value = String(text[valueStart..<index])
      }
      if !key.isEmpty { result[key] = value }
    }
    return result
  }

  /// The comma between the attributes and the name: the first one outside quotes, so a
  /// `group-title="Кино, сериалы"` stays whole.
  private static func nameComma(in text: String) -> String.Index? {
    var quote: Character?
    var found: String.Index?
    var index = text.startIndex
    while index < text.endIndex {
      let character = text[index]
      if let open = quote {
        if character == open { quote = nil }
      } else if character == "\"" {
        quote = character
      } else if character == "," {
        // The name may hold commas too; the attributes end at the first comma after the
        // last attribute, which is the first unquoted one.
        found = index
        break
      }
      index = text.index(after: index)
    }
    return found
  }
}

private extension Optional where Wrapped == String {
  var nonEmpty: String? {
    guard let self else { return nil }
    let trimmed = self.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : trimmed
  }
}
