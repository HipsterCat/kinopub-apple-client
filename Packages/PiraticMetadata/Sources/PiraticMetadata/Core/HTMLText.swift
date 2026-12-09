//
//  HTMLText.swift
//  PiraticMetadata
//
//  Plain text out of the HTML some sources send in their text fields: Kinopoisk facts
//  and reviews (`<a href=…>`, `&#171;`, `&laquo;`, `<br />`), MyShows comments
//  (`&quot;`, sometimes escaped twice). One decoder for all of them — a fixed table of
//  a few entities left `&#171;Повелители вселенной&#187;` on the Facts cards
//  (Sasha, 2026-12-09).
//

import Foundation

public enum HTMLText {
  /// Tags dropped (`<br>` and `</p>` become line breaks), every entity decoded —
  /// named, decimal and hex — and surrounding whitespace trimmed. Line structure is
  /// kept: trailing spaces before a break go, three or more breaks collapse to one
  /// blank line.
  public static func plain(_ raw: String) -> String {
    var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
    text = text.replacingOccurrences(of: #"<br\s*/?>|</p\s*>"#, with: "\n",
                                     options: [.regularExpression, .caseInsensitive])
    text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    text = decodeEntities(text)
    text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
    text = text.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
    text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Entities only, tags left as they are. Text escaped twice (`&amp;#34;`, seen on
  /// MyShows) gets a second pass; an unknown name (`&unknown;`) and a bare `&` stay.
  public static func decodeEntities(_ raw: String) -> String {
    var text = raw
    for _ in 0..<2 {
      let decoded = decodeEntityPass(text)
      if decoded == text { break }
      text = decoded
    }
    return text
  }

  private static let namedEntities: [String: String] = [
    "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": "\u{00A0}", "amp": "&",
    "laquo": "«", "raquo": "»", "mdash": "—", "ndash": "–", "hellip": "…",
    "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "bdquo": "„", "sbquo": "‚",
    "minus": "−", "shy": "\u{00AD}", "thinsp": "\u{2009}", "ensp": "\u{2002}", "emsp": "\u{2003}",
    "copy": "©", "reg": "®", "trade": "™", "deg": "°", "middot": "·", "bull": "•",
    "times": "×", "frac12": "½", "frac14": "¼", "frac34": "¾", "sup2": "²", "sup3": "³",
    "eacute": "é", "egrave": "è", "aacute": "á", "agrave": "à", "oacute": "ó", "uuml": "ü",
    "ouml": "ö", "auml": "ä", "ccedil": "ç", "ntilde": "ñ", "szlig": "ß", "iacute": "í",
    "euro": "€", "pound": "£", "yen": "¥", "sect": "§", "para": "¶", "prime": "′", "Prime": "″",
  ]

  private static let entityPattern = try? NSRegularExpression(
    pattern: #"&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,7});"#)

  /// One pass over `&name;`, `&#171;` and `&#xAB;`; anything else stays as written.
  private static func decodeEntityPass(_ text: String) -> String {
    guard text.contains("&"), let regex = entityPattern else { return text }
    let source = text as NSString
    var result = ""
    var cursor = 0
    for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
      result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
      let name = source.substring(with: match.range(at: 1))
      let replacement: String?
      if name.hasPrefix("#x") || name.hasPrefix("#X") {
        replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(scalar)
      } else if name.hasPrefix("#") {
        replacement = UInt32(name.dropFirst()).flatMap(scalar)
      } else {
        replacement = namedEntities[name] ?? namedEntities[name.lowercased()]
      }
      result += replacement ?? source.substring(with: match.range)
      cursor = match.range.location + match.range.length
    }
    result += source.substring(from: cursor)
    return result
  }

  /// A code point as text; NUL and lone surrogates are not characters and stay encoded.
  private static func scalar(_ value: UInt32) -> String? {
    guard value != 0, let scalar = Unicode.Scalar(value) else { return nil }
    return String(Character(scalar))
  }
}
