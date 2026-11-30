import Foundation

/// A film's money, for the title page's «Кассовые сборы» card (Sasha, 2026-11-30): what the
/// worker's `/v1/boxoffice` found (IMDb / Box Office Mojo, then Kinopoisk), with TMDB's
/// budget and revenue, OMDb's US gross and Wikidata's figures filling what it lacks
/// (`TitleMetadata.resolvedBoxOffice`).
public struct BoxOffice: Sendable, Hashable {
  /// Whole units of an ISO 4217 currency.
  public struct Money: Sendable, Hashable {
    public let amount: Int
    public let currency: String

    public init(_ amount: Int, _ currency: String = "USD") {
      self.amount = amount
      self.currency = currency
    }
  }

  public var budget: Money?
  public var worldwide: Money?
  /// The US and Canada, as Box Office Mojo counts «Domestic».
  public var domestic: Money?
  /// Worldwide minus domestic.
  public var international: Money?
  /// The first domestic weekend.
  public var opening: Money?
  /// The day that weekend ended, `yyyy-MM-dd`.
  public var openingDate: String?
  /// Russia (and the CIS, as Kinopoisk counts it).
  public var russia: Money?
  public var marketing: Money?
  /// Where the figures came from, best first: "imdb", "boxofficemojo", "kinopoisk", "tmdb",
  /// "omdb", "wikidata".
  public var sources: [String] = []

  public init(budget: Money? = nil, worldwide: Money? = nil, domestic: Money? = nil,
              international: Money? = nil, opening: Money? = nil, openingDate: String? = nil,
              russia: Money? = nil, marketing: Money? = nil, sources: [String] = []) {
    self.budget = budget
    self.worldwide = worldwide
    self.domestic = domestic
    self.international = international
    self.opening = opening
    self.openingDate = openingDate
    self.russia = russia
    self.marketing = marketing
    self.sources = sources
  }

  /// Nothing grossed is known: a budget alone is not a box office.
  public var hasGross: Bool { worldwide != nil || domestic != nil || russia != nil }

  /// Worldwide over budget, when both are in one currency and the budget is known.
  public var multiple: Double? {
    guard let budget, let worldwide, budget.currency == worldwide.currency, budget.amount > 0 else { return nil }
    return Double(worldwide.amount) / Double(budget.amount)
  }

  /// Worldwide minus budget, in their currency. Before the cinemas' share and marketing:
  /// what the gross says, not what the studio kept.
  public var profit: Money? {
    guard let budget, let worldwide, budget.currency == worldwide.currency else { return nil }
    return Money(worldwide.amount - budget.amount, worldwide.currency)
  }

  /// `part` as a share of `whole`, 0…1, when both are in one currency.
  public static func share(_ part: Money?, of whole: Money?) -> Double? {
    guard let part, let whole, part.currency == whole.currency, whole.amount > 0 else { return nil }
    return Double(part.amount) / Double(whole.amount)
  }
}

extension TitleMetadata {
  /// The worker's figures with the other sources filling the gaps; nil when nothing grossed
  /// is known. Series have none (TMDB and IMDb keep box office for films).
  public var resolvedBoxOffice: BoxOffice? {
    var result = boxOffice ?? BoxOffice()
    func note(_ source: String) { if !result.sources.contains(source) { result.sources.append(source) } }
    if result.budget == nil, let budget, budget > 0 { result.budget = .init(budget); note("tmdb") }
    if result.domestic == nil, let boxOfficeUSD, boxOfficeUSD > 0 { result.domestic = .init(boxOfficeUSD); note("omdb") }
    if result.worldwide == nil {
      if let boxOfficeWorldwideUSD, boxOfficeWorldwideUSD > 0 {
        result.worldwide = .init(boxOfficeWorldwideUSD); note("wikidata")
      } else if let revenue, revenue > 0 {
        result.worldwide = .init(revenue); note("tmdb")
      }
    }
    if result.international == nil, let world = result.worldwide, let domestic = result.domestic,
       world.currency == domestic.currency, world.amount > domestic.amount {
      result.international = .init(world.amount - domestic.amount, world.currency)
    }
    return result.hasGross ? result : nil
  }
}
