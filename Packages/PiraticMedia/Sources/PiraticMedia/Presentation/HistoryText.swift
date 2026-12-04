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
    let formatter = DateFormatter()
    formatter.locale = language.locale
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "d MMMM yyyy"
    return formatter.string(from: day)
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
    let formatter = DateFormatter()
    formatter.locale = language.locale
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "d MMMM yyyy"
    return formatter.string(from: day)
  }
}
