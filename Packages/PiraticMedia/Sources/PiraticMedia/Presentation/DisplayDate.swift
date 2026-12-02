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
  /// This locale's words on the viewer's own clock: 12- or 24-hour as System Settings
  /// has it (Region, «24-hour time»), whatever the interface language — a US Mac reads
  /// «4:00 PM» in a Russian line too. Sasha, 2026-12-03: respect the user's settings.
  var systemClock: Locale {
    var components = Locale.Components(locale: self)
    components.hourCycle = Locale.autoupdatingCurrent.hourCycle
    return Locale(components: components)
  }
}
