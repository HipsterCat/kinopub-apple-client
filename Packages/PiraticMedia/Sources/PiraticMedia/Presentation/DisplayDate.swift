import Foundation

public extension Date {
  /// Keep the locale's date and time layout with a bare year in Russian.
  func formattedForDisplay(_ style: Date.FormatStyle) -> String {
    let value = formatted(style)
    guard style.locale.language.languageCode?.identifier == "ru" else { return value }
    return value.replacingOccurrences(of: #"(?<=\p{Nd})\h+г\."#, with: "", options: .regularExpression)
  }
}

public extension Locale {
  /// This locale on its language's own clock: 24-hour in Russian even when the region
  /// (Sasha's Mac in the UAE) defaults to 12-hour, so a Russian line never reads «4:00 PM».
  var languageClock: Locale {
    guard let code = language.languageCode?.identifier else { return self }
    var components = Locale.Components(locale: self)
    components.hourCycle = Locale(identifier: code).hourCycle
    return Locale(components: components)
  }
}
