//
//  MediaLanguageGroup.swift
//

import Foundation

/// One language on the detail page: a semibold title and the kind/studio lines under it.
public struct MediaLanguageGroup: Hashable, Identifiable, Sendable {
  public var id: String { key }
  public let key: String
  public let name: String
  public let detailLines: [String]
  /// The same dub kinds as `detailLines`, in parts, for a row that draws the kind's mark
  /// beside it: «[MVO] Многоголосый: заКАДРЫ, неизвестно» (Sasha, 2026-12-06). Audio only.
  public let kinds: [Kind]
  /// The lines under the kinds that are not a kind: «Также звучат: …», «Язык не указан».
  public let notes: [String]

  /// One dub kind within a language.
  public struct Kind: Hashable, Sendable {
    /// «Многоголосый», «Оригинал».
    public let label: String
    /// kino.pub's short word for it — «DUB», «MVO», «DVO», «VO», «AVO». Nil for the
    /// original sound and for a kind without one.
    public let tag: String?
    /// Who voiced it; «неизвестно» for an unnamed one beside named ones.
    public let studios: [String]

    public init(label: String, tag: String?, studios: [String]) {
      self.label = label
      self.tag = tag
      self.studios = studios
    }
  }

  public init(key: String, name: String, detailLines: [String],
              kinds: [Kind] = [], notes: [String] = []) {
    self.key = key
    self.name = name
    self.detailLines = detailLines
    self.kinds = kinds
    self.notes = notes
  }
}

/// Which language blocks stay visible under the App Store–style "and N more" clamp.
///
/// Preferred languages (system + app) always stay open, English is kept as a base
/// even when it is not preferred, and a single leftover language is promoted rather
/// than hidden behind "and 1 more".
public enum LanguageListVisibility {

  public static func partition(_ groups: [MediaLanguageGroup],
                               preferredLanguages: [String],
                               alwaysIncludeEnglish: Bool = true)
  -> (visible: [MediaLanguageGroup], hiddenCount: Int) {
    guard !groups.isEmpty else { return ([], 0) }

    var keep = Set(preferredLanguages.map(SubtitleTracks.languageKey))
    if alwaysIncludeEnglish { keep.insert("en") }

    var visible = groups.filter { keep.contains($0.key) }
    var hidden = groups.filter { !keep.contains($0.key) }

    // Nothing matched preferred/English — still show at least the first language.
    if visible.isEmpty {
      visible = [groups[0]]
      hidden = Array(groups.dropFirst())
    }

    // A solitary leftover is cheaper to spell out than "and 1 more".
    if hidden.count == 1 {
      visible.append(contentsOf: hidden)
      hidden = []
    }

    return (visible, hidden.count)
  }
}
