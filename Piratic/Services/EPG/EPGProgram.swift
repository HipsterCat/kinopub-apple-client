//
//  EPGProgram.swift
//  Piratic
//
//  One programme on a live channel's schedule (EPG).
//

import Foundation
import KinoPubBackend

/// A broadcast on a channel: what it is called, when it starts and when it ends.
struct EPGProgram: Hashable, Codable, Sendable {
  let title: String
  let start: Date
  let stop: Date

  /// On air at `date`.
  func isLive(at date: Date) -> Bool { start.isOnOrBefore(date) && date < stop }

  /// A live broadcast, as the guide marks it in the title: «Live: SportsCenter». The mark
  /// is drawn as the red LIVE badge instead (Sasha, 2026-12-02).
  var isLiveBroadcast: Bool { Self.liveMark(in: title) != nil }

  /// The title without the guide's «Live: » mark.
  var displayTitle: String {
    guard let mark = Self.liveMark(in: title) else { return title }
    let rest = title[mark.upperBound...].trimmingCharacters(in: .whitespaces)
    return rest.isEmpty ? title : rest
  }

  private static let liveMarks = ["live", "прямой эфир", "прямая трансляция"]

  /// «Live:», «LIVE -», «Прямой эфир.» at the start of a title.
  private static func liveMark(in title: String) -> Range<String.Index>? {
    let trimmed = title.drop { $0.isWhitespace }
    for mark in liveMarks {
      guard let found = trimmed.range(of: mark, options: [.caseInsensitive, .anchored]) else { continue }
      var end = found.upperBound
      while end < title.endIndex, title[end] == " " { end = title.index(after: end) }
      guard end < title.endIndex, ":-–—.".contains(title[end]) else { continue }
      return title.startIndex..<title.index(after: end)
    }
    return nil
  }
}

extension Array where Element == EPGProgram {
  /// What is on air at `date`, from a schedule in start order.
  func live(at date: Date) -> EPGProgram? {
    first { $0.isLive(at: date) }
  }
}
