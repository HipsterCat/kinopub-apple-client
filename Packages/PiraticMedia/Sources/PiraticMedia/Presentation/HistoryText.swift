import Foundation

/// **When a history play happened** — «27 января в 20:54», «27 January at 20:54».
public struct HistoryEventText: Hashable, Sendable {
  public let date: Date

  public init?(_ date: Date?) {
    guard let date else { return nil }
    self.date = date
  }

  public func formatted(language: MediaLanguage = .current,
                        timeZone: TimeZone = .current) -> String {
    let day = Self.string(from: date, template: "d MMMM", language: language, timeZone: timeZone)
    let time = Self.clock(from: date, language: language, timeZone: timeZone)
    switch language {
    case .ru: return "\(day) в \(time)"
    case .en: return "\(day) at \(time)"
    }
  }

  /// The time alone, local and 24-hour — «20:39». For a card under a day heading.
  public func time(language: MediaLanguage = .current,
                   timeZone: TimeZone = .current) -> String {
    Self.clock(from: date, language: language, timeZone: timeZone)
  }

  private static func clock(from date: Date, language: MediaLanguage, timeZone: TimeZone) -> String {
    let formatter = DateFormatter()
    formatter.locale = language.locale
    formatter.timeZone = timeZone
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: date)
  }

  static func string(from date: Date,
                     template: String,
                     language: MediaLanguage,
                     timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = language.locale
    formatter.timeZone = timeZone
    formatter.setLocalizedDateFormatFromTemplate(template)
    return formatter.string(from: date)
  }
}

/// **The day a history play belongs to** — «Сегодня», «Вчера», «15 сентября 2026».
public struct HistoryDayText: Hashable, Sendable {
  public let day: Date

  public init(_ day: Date) {
    self.day = day
  }

  public func formatted(language: MediaLanguage = .current,
                        calendar: Calendar = .current,
                        now: Date = Date()) -> String {
    if calendar.isDate(day, inSameDayAs: now) {
      return language == .ru ? "Сегодня" : "Today"
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(day, inSameDayAs: yesterday) {
      return language == .ru ? "Вчера" : "Yesterday"
    }
    // Fixed pattern, not `setLocalizedDateFormatFromTemplate("d MMMM yyyy")` —
    // ru_RU's template appends " г." ("10 сентября 2026 г."). Product copy is
    // the date without that suffix («15 сентября 2026»).
    return FixedPatternDates.string(from: day, pattern: "d MMMM yyyy",
                                    locale: language.locale, timeZone: calendar.timeZone)
  }
}

/// **A release day** — «18 декабря 2026», without ru_RU's « г.» (the same fixed pattern
/// as `HistoryDayText`, minus «Сегодня» / «Вчера»: a premiere is a date, not a play).
public struct ReleaseDayText: Hashable, Sendable {
  public let day: Date

  public init(_ day: Date) {
    self.day = day
  }

  public func formatted(language: MediaLanguage = .current, calendar: Calendar = .current) -> String {
    FixedPatternDates.string(from: day, pattern: "d MMMM yyyy",
                             locale: language.locale, timeZone: calendar.timeZone)
  }
}

/// One `DateFormatter` per fixed pattern, locale and time zone, kept. Card captions format
/// their release day in `body`, and a new formatter on every call was the most expensive
/// thing a shelf card did while Home scrolled on the Mac (Instruments, 2026-12-06).
/// `DateFormatter.string(from:)` is thread-safe; only the cache needs the lock.
enum FixedPatternDates {
  private struct Key: Hashable {
    let pattern: String
    let locale: String
    let timeZone: String
  }

  nonisolated(unsafe) private static var cache: [Key: DateFormatter] = [:]
  private static let lock = NSLock()

  static func string(from date: Date, pattern: String, locale: Locale, timeZone: TimeZone) -> String {
    formatter(pattern: pattern, locale: locale, timeZone: timeZone).string(from: date)
  }

  private static func formatter(pattern: String, locale: Locale, timeZone: TimeZone) -> DateFormatter {
    let key = Key(pattern: pattern, locale: locale.identifier, timeZone: timeZone.identifier)
    lock.lock()
    defer { lock.unlock() }
    if let formatter = cache[key] { return formatter }
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = timeZone
    formatter.dateFormat = pattern
    cache[key] = formatter
    return formatter
  }
}
