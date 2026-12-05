import Foundation

/// The next pages of one source's reviews, for the reviews list that pages on as it is
/// scrolled. Nothing is stored: a page is asked for when the list reaches its end (Sasha,
/// 2026-11-30: «можно было бы бесконечно подгружать, мы же их не храним»).
///
/// Sources that page: Kinopoisk (the keyless proxy, `?page=`), Trakt (`/comments/likes`,
/// `page`), Must (the worker's `/v1/must/{id}/reviews`, `offset`), MyShows films (the whole
/// thread asked once when the page opens, then paged in memory); Yandex, Okko and soap4.me
/// send what the worker read.
public struct ReviewPager: Sendable {
  /// Where a source's reviews page on from.
  public enum Feed: Hashable, Sendable {
    case kinopoisk(filmID: Int)
    case trakt(imdb: String, isSeries: Bool)
    case must(id: Int, isShow: Bool)
    case myShowsMovie(id: Int)

    /// The first cursor the list asks for. Pages the title page already holds come back
    /// again where it kept only part of them (Trakt's 20 of 50, Must's Russian-first 20 of
    /// 40); the list skips reviews it shows already.
    public var firstCursor: Int {
      switch self {
      case .kinopoisk: 2
      case .trakt: 1
      case .must: 0
      case .myShowsMovie: 0
      }
    }
  }

  private let kinopoisk: KinopoiskProxySource
  private let trakt: TraktSource
  private let must: MustSource
  private let myShows: MyShowsSource?

  public init(kinopoisk: KinopoiskProxySource, trakt: TraktSource, must: MustSource,
              myShows: MyShowsSource? = nil) {
    self.kinopoisk = kinopoisk
    self.trakt = trakt
    self.must = must
    self.myShows = myShows
  }

  public func page(_ feed: Feed, cursor: Int) async throws -> ReviewPage {
    switch feed {
    case .kinopoisk(let filmID):
      return try await kinopoisk.reviewPage(filmId: filmID, page: cursor)
    case .trakt(let imdb, let isSeries):
      return try await trakt.commentsPage(imdb: imdb, isSeries: isSeries, page: cursor)
    case .must(let id, let isShow):
      return try await must.reviewsPage(mustID: id, isShow: isShow, offset: cursor)
    case .myShowsMovie(let id):
      guard let myShows else { throw MetadataError.notConfigured }
      return try await myShows.movieCommentsPage(id: id, offset: cursor)
    }
  }
}
