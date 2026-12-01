//
//  SubtitleText.swift
//  PiraticMetadata
//
//  Bytes of a downloaded subtitle → text → WebVTT the system player can show as an HLS
//  subtitle rendition.
//

import Foundation

public enum SubtitleText {

  /// The file's text. UTF-8 / UTF-16 by their marks; otherwise UTF-8 when it is valid, and
  /// the legacy code page of the language when not — Russian SRTs are still often
  /// Windows-1251, which read as UTF-8 fails and as Latin-1 turns into «Ïðèâåò».
  public static func decode(_ data: Data, language: String) -> String? {
    if data.starts(with: [0xEF, 0xBB, 0xBF]) {
      return String(data: data.dropFirst(3), encoding: .utf8)
    }
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
      return String(data: data, encoding: .utf16)
    }
    if let text = String(data: data, encoding: .utf8) { return text }
    let cyrillic: Set<String> = ["ru", "uk", "be", "bg", "sr", "mk", "kk", "ky", "tg", "mn"]
    let fallback: String.Encoding = cyrillic.contains(language.lowercased()) ? .windowsCP1251 : .windowsCP1252
    return String(data: data, encoding: fallback) ?? String(data: data, encoding: .isoLatin1)
  }

  /// SubRip or WebVTT in, WebVTT out, with the `X-TIMESTAMP-MAP` an HLS WebVTT segment
  /// needs. `mpegts` is the stream's first presentation time in 90 kHz ticks: cue 00:00 is
  /// laid on it. Nil when the text holds no cue at all.
  public static func webVTT(from text: String, mpegts: Int = 0) -> String? {
    let cues = parseCues(text)
    guard !cues.isEmpty else { return nil }
    var out = "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:\(mpegts),LOCAL:00:00:00.000\n"
    for cue in cues {
      out += "\n\(timestamp(cue.start)) --> \(timestamp(cue.end))\n\(cue.text)\n"
    }
    return out
  }

  /// When the last cue ends, in seconds.
  public static func lastCueEnd(_ text: String) -> Double? {
    parseCues(text).map(\.end).max()
  }

  struct Cue: Equatable {
    var start: Double
    var end: Double
    var text: String
  }

  /// Blocks separated by blank lines; the line with `-->` is the timing, what follows is
  /// the text. SRT's counter lines, VTT's header, NOTE and STYLE blocks fall away by
  /// having no timing line.
  static func parseCues(_ text: String) -> [Cue] {
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    var cues: [Cue] = []
    for block in normalized.components(separatedBy: "\n\n") {
      let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
      guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
      let parts = lines[timingIndex].components(separatedBy: "-->")
      guard parts.count == 2,
            let start = seconds(parts[0]),
            let end = seconds(parts[1].split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""),
            end > start else { continue }
      let body = lines[(timingIndex + 1)...]
        .map(cleaned)
        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        .joined(separator: "\n")
      guard !body.isEmpty else { continue }
      cues.append(Cue(start: start, end: end, text: body))
    }
    return cues.sorted { $0.start < $1.start }
  }

  /// `00:01:02,345`, `01:02.345`, `0:01:02.34` → seconds.
  static func seconds(_ raw: String) -> Double? {
    let value = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
    let fields = value.split(separator: ":")
    guard (2...3).contains(fields.count) else { return nil }
    var total = 0.0
    for field in fields {
      guard let number = Double(field), number.isFinite, number >= 0 else { return nil }
      total = total * 60 + number
    }
    // Nothing runs longer than a day; past that a cue is garbage, and could not become
    // milliseconds without overflowing.
    return total <= 86_400 ? total : nil
  }

  static func timestamp(_ seconds: Double) -> String {
    let millis = Int((seconds * 1000).rounded())
    let h = millis / 3_600_000
    let m = millis / 60_000 % 60
    let s = millis / 1000 % 60
    let ms = millis % 1000
    return String(format: "%02d:%02d:%02d.%03d", h, m, s, ms)
  }

  /// Keeps `<i>`, `<b>`, `<u>`; drops SSA override blocks (`{\an8}`) and `<font>`, which
  /// WebVTT does not know; escapes a bare `&` and `<` that would break the cue.
  static func cleaned(_ line: String) -> String {
    var text = line.replacing(#/\{\\[^}]*\}/#, with: "")
    text = text.replacing(#/</?font[^>]*>/#.ignoresCase(), with: "")
    text = text.replacing(#/&(?![a-zA-Z]+;|#\d+;)/#, with: "&amp;")
    text = text.replacing(#/<(?!/?[ibu]>)/#.ignoresCase(), with: "&lt;")
    return text
  }
}
