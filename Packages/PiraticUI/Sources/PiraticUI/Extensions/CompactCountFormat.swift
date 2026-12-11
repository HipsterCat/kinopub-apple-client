//
//  CompactCountFormat.swift
//  PiraticUI
//
//  Short vote / view counts for score chips and detail tiles.
//  Always Latin `K` / `M` — never locale compact names (тыс. / млн).
//  Rounds; does not truncate (1_100_000 → "1.1M", not "1M").
//  The decimal separator is the viewer's own (System Settings › Language & Region):
//  «1.2K» or «1,2K» (Sasha, 2026-12-02: «даже формат цифр есть у мака»).
//
//  Poster / hero rules (KP-33): under 10K keep up to one decimal; from 10K
//  whole thousands only (`10K`); from 1M up to two decimals (`1.45M`).
//

import Foundation
import os

public enum CompactCountFormat {

  /// Compact form for vote chips and similar: `999` · `1.2K` · `10K` · `555K` · `1.1M` · `15.56M`.
  public static func string(_ value: Int, locale: Locale = .current) -> String {
    guard value >= 0 else { return string(0, locale: locale) }
    switch value {
    case ..<1_000:
      return "\(value)"
    case ..<10_000:
      let thousands = Double(value) / 1_000
      let rounded = round(thousands, fractionDigits: 1)
      // 9_950… → 10.0K — promote into the no-decimal band.
      if rounded >= 10 {
        return format(Double(value) / 1_000, fractionDigits: 0, locale: locale) + "K"
      }
      return format(rounded, fractionDigits: 1, locale: locale) + "K"
    case ..<1_000_000:
      let thousands = Double(value) / 1_000
      let rounded = round(thousands, fractionDigits: 0)
      // 999_500… → 1000K — promote to millions.
      if rounded >= 1_000 {
        return format(Double(value) / 1_000_000, fractionDigits: 2, locale: locale) + "M"
      }
      return format(rounded, fractionDigits: 0, locale: locale) + "K"
    default:
      return format(Double(value) / 1_000_000, fractionDigits: 2, locale: locale) + "M"
    }
  }

  /// View counts on a score tile: full grouped number under 100_000, then `string(_:)`.
  public static func views(_ value: Int, locale: Locale = .current) -> String {
    guard value >= 0 else { return views(0, locale: locale) }
    if value < 100_000 {
      return value.formatted(.number.grouping(.automatic).locale(locale))
    }
    return string(value, locale: locale)
  }

  // MARK: - Private

  private static func round(_ value: Double, fractionDigits: Int) -> Double {
    let factor = pow(10.0, Double(fractionDigits))
    return (value * factor).rounded() / factor
  }

  private static func format(_ value: Double, fractionDigits: Int, locale: Locale) -> String {
    let rounded = round(value, fractionDigits: fractionDigits)
    return formatter(fractionDigits: fractionDigits, locale: locale)
      .string(from: NSNumber(value: rounded)) ?? "\(rounded)"
  }

  /// One formatter per locale and precision. A `NumberFormatter` is costly to make (ICU
  /// setup), and every card's vote counts came through here on every body run: a scrolling
  /// Mac Home sampled it on the main thread (2026-12-11). Formatting with a configured
  /// formatter is thread-safe; the cache itself is behind a lock.
  private static func formatter(fractionDigits: Int, locale: Locale) -> NumberFormatter {
    let key = "\(locale.identifier)#\(fractionDigits)"
    return formatters.withLockUnchecked { cache in
      if let made = cache[key] { return made }
      let formatter = NumberFormatter()
      formatter.locale = locale
      formatter.numberStyle = .decimal
      // «15.56M», never «15 560» style grouping inside a compact count.
      formatter.usesGroupingSeparator = false
      formatter.minimumFractionDigits = 0
      formatter.maximumFractionDigits = fractionDigits
      cache[key] = formatter
      return formatter
    }
  }

  private static let formatters = OSAllocatedUnfairLock<[String: NumberFormatter]>(initialState: [:])
}
