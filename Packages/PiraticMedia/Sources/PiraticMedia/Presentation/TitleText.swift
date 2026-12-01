import Foundation

/// Selects the supplied title for the interface language. KinoPub's second title
/// can be an international name or a native-script original.
public enum MediaTitleText {
  public static func preferred(localized: String?, original: String?,
                               language: MediaLanguage = .current) -> String? {
    switch language {
    case .ru: return localized.nonBlank ?? original.nonBlank
    case .en: return original.nonBlank ?? localized.nonBlank
    }
  }
}

/// **How many seasons** — «3 сезона», «1 season». Plural-correct in both languages; the
/// Apple TV app's own count where a series has no single runtime.
public struct SeasonCountText: Hashable, Sendable {
  public let count: Int

  public init?(_ count: Int?) {
    guard let count, count > 0 else { return nil }
    self.count = count
  }

  public func formatted(language: MediaLanguage = .current) -> String {
    switch language {
    case .en:
      return count == 1 ? "1 season" : "\(count) seasons"
    case .ru:
      let lastTwo = count % 100
      let last = count % 10
      let word: String
      if (11...14).contains(lastTwo) {
        word = "сезонов"
      } else if last == 1 {
        word = "сезон"
      } else if (2...4).contains(last) {
        word = "сезона"
      } else {
        word = "сезонов"
      }
      return "\(count) \(word)"
    }
  }
}

/// **How many episodes just came out** — «7 новых серий», «2 новые серии», «21 новая
/// серия»; a single one is «новая серия» / «new episode», without the number. The
/// new-episode notification's title after the series name: «Раскопки: 7 новых серий»
/// (Sasha, 2026-12-01).
public struct NewEpisodesCountText: Hashable, Sendable {
  public let count: Int

  public init?(_ count: Int?) {
    guard let count, count > 0 else { return nil }
    self.count = count
  }

  public func formatted(language: MediaLanguage = .current) -> String {
    switch language {
    case .en:
      return count == 1 ? "new episode" : "\(count) new episodes"
    case .ru:
      if count == 1 { return "новая серия" }
      let lastTwo = count % 100
      let last = count % 10
      if (11...14).contains(lastTwo) {
        return "\(count) новых серий"
      } else if last == 1 {
        return "\(count) новая серия"
      } else if (2...4).contains(last) {
        return "\(count) новые серии"
      } else {
        return "\(count) новых серий"
      }
    }
  }
}

/// **How many episodes are still unwatched, as a Library header** — «156 серий»,
/// «156 episodes». Plural-correct; the count is the header, the section title
/// already says they are unwatched.
public struct UnwatchedEpisodesCountText: Hashable, Sendable {
  public let count: Int

  public init(_ count: Int) {
    self.count = count
  }

  public func formatted(language: MediaLanguage = .current) -> String {
    switch language {
    case .en:
      return count == 1 ? "1 episode" : "\(count) episodes"
    case .ru:
      let lastTwo = count % 100
      let last = count % 10
      if (11...14).contains(lastTwo) {
        return "\(count) серий"
      } else if last == 1 {
        return "\(count) серия"
      } else if (2...4).contains(last) {
        return "\(count) серии"
      } else {
        return "\(count) серий"
      }
    }
  }
}

/// **How many titles are left unfinished, as a Library header** — «14 недосмотрено»,
/// «14 unfinished». The Library's Continue.
public struct UnfinishedCountText: Hashable, Sendable {
  public let count: Int

  public init(_ count: Int) {
    self.count = count
  }

  public func formatted(language: MediaLanguage = .current) -> String {
    switch language {
    case .en:
      return "\(count) unfinished"
    case .ru:
      return "\(count) недосмотрено"
    }
  }
}

/// **How many titles in a bookmark folder** — «Всего 694», «Total 694».
public struct TotalCountText: Hashable, Sendable {
  public let count: Int

  public init(_ count: Int) {
    self.count = count
  }

  public func formatted(language: MediaLanguage = .current) -> String {
    switch language {
    case .en:
      return "Total \(count)"
    case .ru:
      return "Всего \(count)"
    }
  }
}

/// **How many episodes are still unwatched** — «3 серии», «3 episodes». The line a
/// followed series wears under its cover in the Library; plural-correct in both languages.
public struct EpisodesLeftText: Hashable, Sendable {
  public let count: Int

  public init?(_ count: Int?) {
    guard let count, count > 0 else { return nil }
    self.count = count
  }

  public func formatted(language: MediaLanguage = .current) -> String {
    switch language {
    case .en:
      return count == 1 ? "1 episode" : "\(count) episodes"
    case .ru:
      let lastTwo = count % 100
      let last = count % 10
      let word: String
      if (11...14).contains(lastTwo) {
        word = "серий"
      } else if last == 1 {
        word = "серия"
      } else if (2...4).contains(last) {
        word = "серии"
      } else {
        word = "серий"
      }
      return "\(count) \(word)"
    }
  }
}

/// **A title in one line** — «2025   1ч 55м   Боевик, Драма   Япония»: when, how long (a
/// series: how many seasons), what, where. The focus preview's line.
public struct TitleMetaLine: Hashable, Sendable {
  public let entity: MediaEntity

  public init(_ entity: MediaEntity) {
    self.entity = entity
  }

  /// When and how long: the year, then a series' season count or a film's runtime.
  /// A series with no count (a listing) says no runtime — every episode summed is none.
  public func releaseParts(language: MediaLanguage = .current) -> [String] {
    var parts: [String] = []
    if let year = entity.release?.year { parts.append(String(year)) }
    switch entity.kind {
    case .show:
      if let seasons = SeasonCountText(entity.seasonCount) {
        parts.append(seasons.formatted(language: language))
      }
    case .movie, .episode, .season, .extra:
      if let runtime = entity.runtime,
         let text = RuntimeText(seconds: runtime).text(for: .detailRuntime, language: language) {
        parts.append(text)
      }
    }
    return parts
  }

  /// - Parameter genreCount: how many genres — **one**, the primary, as the player says
  ///   (user's call, D7, 2026-10-04).
  public func formatted(genreCount: Int = 1, language: MediaLanguage = .current) -> String {
    var parts = releaseParts(language: language)
    let genres = entity.genres.prefix(genreCount)
      .map { $0.name.value(languageCode: language.rawValue) }
    if !genres.isEmpty { parts.append(genres.joined(separator: ", ")) }
    if let country = entity.countries.first { parts.append(country) }
    return parts.joined(separator: "   ")
  }
}
