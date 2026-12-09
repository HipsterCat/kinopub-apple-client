import Foundation

public enum MetadataSourceID: String, Sendable, Hashable, Codable {
  case tmdb
  case trakt
  /// omdbapi.com with the viewer's own key.
  case omdb
  /// Douban, through our worker's signed Frodo route.
  case douban
  /// Wikidata's public API: ids on other sites, box office, Wikipedia.
  case wikidata
  /// MyShows.me's public JSON-RPC API: series (v2) and films (v3).
  case myShows
  /// Must (mustapp.com) through our worker: its score, rates and viewers' reviews.
  case must
  /// Yandex search's film card through our worker: its 1…5 star rating and viewers' reviews.
  case yandex
  /// soap4.me through our worker: its viewers' score, reviews and episode scores.
  case soap4me
  /// Иви (ivi.ru) through our worker: its viewers' score, by Kinopoisk id.
  case ivi
  /// Okko through our worker (Russian proxy): its viewers' average and reviews, by Kinopoisk id.
  case okko
  /// Simkl's viewers' score through our worker, by the title's Simkl id or its IMDb / TMDB / MAL match.
  case simkl
  /// TVmaze through our worker: episode air times to the minute, episode names.
  case tvmaze
  /// Official MyAnimeList API v2 (`X-MAL-CLIENT-ID`). Anime ratings.
  case myAnimeList
  /// Shikimori (OAuth + GraphQL). Prepared for `user_rates`; not a live source yet.
  case shikimori
  /// Plex's cloud catalogue (Discover), with the viewer's Plex account.
  case plex
  case kinopoisk
  /// Keyless kpapp.link proxy (same unofficial Kinopoisk payload the community fork uses).
  case kinopoiskProxy
  /// Kinopoisk's and IMDb's live scores through our worker (Kinopoisk GraphQL).
  case kinopoiskLive
  /// Rotten Tomatoes, Metacritic and Letterboxd from their own pages, through our worker.
  case criticsLive
  /// Awards (Kinopoisk), IMDb's Parents Guide and Does the Dog Die?, through our worker.
  case advisory
  /// One `/v2/title` card from our worker, by kino.pub id.
  case titleCard
  /// TheIntroDB (theintrodb.org): skip times, read without a key.
  case introdb
  /// SkipDB (skipdb.tv): open skip times (ODbL), read without a key.
  case skipDB
  /// IntroDB (introdb.app): skip times by IMDb id, open data (ODbL), read without a key.
  case introDBApp
  /// AniSkip (aniskip.com): anime openings, endings and recaps by MyAnimeList id.
  case aniSkip
  /// Anime Skip (anime-skip.com): anime sections by AniList id, GraphQL.
  case animeSkip
  /// AniLibria (anilibria.top): anime opening and ending times of its own releases.
  case aniLibria
}

public enum MetadataError: Error, Sendable, Equatable {
  case notConfigured
  case badURL
  case httpStatus(Int)
  case decodingFailed
  case notFound
}
