import Foundation

/// **When a history play happened** — «27 января в 8:54 PM», «27 January at 20:54».
///
/// The clock is the viewer's own: 12- or 24-hour as System Settings has it, whatever the
/// interface language (`Locale.systemClock`). It used to be a fixed «HH:mm», which put a
/// 24-hour time on a Mac set to 12-hour (Sasha, 2026-12-06: «не уважаешь настройку?»).
public struct HistoryEventText: Hashable, Sendable {
  public let date: Date

  /// How much of the moment a card under a dated heading still has to say.
  public enum Style: Hashable, Sendable {
    /// «27 января в 8:54 PM» — under a month, a year, «Предыдущие 30 дней», or no heading.
    case dayAndTime
    /// «Пятница в 8:54 PM» — under «Предыдущие 7 дней», where the weekday is enough.
    case weekdayAndTime
    /// «8:54 PM» — under «Сегодня» / «Вчера», which already name the day.
    case time
  }

  public init?(_ date: Date?) {
    guard let date else { return nil }
    self.date = date
  }

  public func text(_ style: Style,
                   language: MediaLanguage = .current,
                   timeZone: TimeZone = .current,
                   hourCycle: Locale.HourCycle = Locale.autoupdatingCurrent.hourCycle) -> String {
    switch style {
    case .dayAndTime: return formatted(language: language, timeZone: timeZone, hourCycle: hourCycle)
    case .weekdayAndTime: return weekdayAndTime(language: language, timeZone: timeZone, hourCycle: hourCycle)
    case .time: return time(language: language, timeZone: timeZone, hourCycle: hourCycle)
    }
  }

  public func formatted(language: MediaLanguage = .current,
                        timeZone: TimeZone = .current,
                        hourCycle: Locale.HourCycle = Locale.autoupdatingCurrent.hourCycle) -> String {
    let day = Self.string(from: date, template: "d MMMM", language: language, timeZone: timeZone)
    return Self.joined(day, Self.clock(date, language, timeZone, hourCycle), language)
  }

  /// «Пятница в 8:54 PM» / «Friday at 8:54 PM».
  public func weekdayAndTime(language: MediaLanguage = .current,
                             timeZone: TimeZone = .current,
                             hourCycle: Locale.HourCycle = Locale.autoupdatingCurrent.hourCycle) -> String {
    let weekday = FixedPatternDates.string(from: date, pattern: "cccc",
                                           locale: language.locale, timeZone: timeZone)
    return Self.joined(weekday.capitalizedFirst(with: language.locale),
                       Self.clock(date, language, timeZone, hourCycle), language)
  }

  /// The time alone, local, on the system's clock — «8:39 PM» / «20:39».
  public func time(language: MediaLanguage = .current,
                   timeZone: TimeZone = .current,
                   hourCycle: Locale.HourCycle = Locale.autoupdatingCurrent.hourCycle) -> String {
    Self.clock(date, language, timeZone, hourCycle)
  }

  private static func joined(_ day: String, _ time: String, _ language: MediaLanguage) -> String {
    switch language {
    case .ru: return "\(day) в \(time)"
    case .en: return "\(day) at \(time)"
    }
  }

  /// The interface language's words on the given hour cycle (the system's by default —
  /// the same rule as `Locale.systemClock`; a parameter so tests pin it).
  private static func clock(_ date: Date, _ language: MediaLanguage, _ timeZone: TimeZone,
                            _ hourCycle: Locale.HourCycle) -> String {
    var components = Locale.Components(locale: language.locale)
    components.hourCycle = hourCycle
    return date.formatted(Date.FormatStyle(locale: Locale(components: components), timeZone: timeZone)
      .hour().minute())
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

/// **The dated heading a history play sits under**, as Notes and Music arrange a list by
/// date: «Сегодня», «Вчера», «Предыдущие 7 дней», «Предыдущие 30 дней», then this year's
/// months («Ноябрь»), then earlier years («2025»). Near plays get fine headings and old
/// ones coarse, so a page of last night's episodes and a page from two years ago both
/// read well without a setting (Sasha, 2026-12-06).
public enum HistoryPeriod: Hashable, Sendable {
  case today
  case yesterday
  case previous7Days
  case previous30Days
  /// A month of the current year, by its 1…12 number.
  case month(Int)
  case year(Int)

  /// The boundaries of one classification pass, worked out once for a whole list.
  public struct Classifier: Sendable {
    let calendar: Calendar
    let startOfToday: Date
    let startOfYesterday: Date
    let start7: Date
    let start30: Date
    let currentYear: Int

    public init(now: Date = Date(), calendar: Calendar = .current) {
      self.calendar = calendar
      startOfToday = calendar.startOfDay(for: now)
      startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
      start7 = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday
      start30 = calendar.date(byAdding: .day, value: -30, to: startOfToday) ?? startOfToday
      currentYear = calendar.component(.year, from: now)
    }

    public func period(for date: Date) -> HistoryPeriod {
      // A play stamped a little in the future (a clock ahead of the server) is today's.
      if date >= startOfToday { return .today }
      if date >= startOfYesterday { return .yesterday }
      if date >= start7 { return .previous7Days }
      if date >= start30 { return .previous30Days }
      let parts = calendar.dateComponents([.year, .month], from: date)
      let year = parts.year ?? currentYear
      guard year == currentYear else { return .year(year) }
      return .month(parts.month ?? 1)
    }
  }

  /// Stable across reloads, for a section's identity.
  public var id: String {
    switch self {
    case .today: return "today"
    case .yesterday: return "yesterday"
    case .previous7Days: return "previous7"
    case .previous30Days: return "previous30"
    case .month(let month): return "month-\(month)"
    case .year(let year): return "year-\(year)"
    }
  }

  /// What a card under this heading still says about when.
  public var eventStyle: HistoryEventText.Style {
    switch self {
    case .today, .yesterday: return .time
    case .previous7Days: return .weekdayAndTime
    case .previous30Days, .month, .year: return .dayAndTime
    }
  }

  public func title(language: MediaLanguage = .current, calendar: Calendar = .current) -> String {
    switch (self, language) {
    case (.today, .ru): return "Сегодня"
    case (.today, .en): return "Today"
    case (.yesterday, .ru): return "Вчера"
    case (.yesterday, .en): return "Yesterday"
    case (.previous7Days, .ru): return "Предыдущие 7 дней"
    case (.previous7Days, .en): return "Previous 7 Days"
    case (.previous30Days, .ru): return "Предыдущие 30 дней"
    case (.previous30Days, .en): return "Previous 30 Days"
    case (.month(let month), _):
      // Standalone month name («Ноябрь», not the genitive «ноября»), capitalised as a
      // heading. Any day of that month does; the 15th keeps clear of time-zone edges.
      let parts = DateComponents(year: calendar.component(.year, from: Date()), month: month, day: 15)
      guard let day = calendar.date(from: parts) else { return "" }
      return FixedPatternDates.string(from: day, pattern: "LLLL", locale: language.locale,
                                      timeZone: calendar.timeZone)
        .capitalizedFirst(with: language.locale)
    case (.year(let year), _):
      return String(year)
    }
  }
}

private extension String {
  /// «пятница» → «Пятница»; the rest left as the locale wrote it.
  func capitalizedFirst(with locale: Locale) -> String {
    guard let first else { return self }
    return String(first).uppercased(with: locale) + dropFirst()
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
