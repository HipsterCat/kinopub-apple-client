//
//  BookmarkSourceMirror.swift
//  Piratic
//
//  The device's «Закладки» copied into the watchlists of the sources the viewer has
//  signed in to (Sasha, 2026-12-06: «плекс/джеллифин/соап/тмдб когда подключены другие
//  источники то там это есть»): Plex's Watchlist and Trakt's. Fire and forget: the local
//  list is the answer on screen, a source that refuses only logs.
//
//  Not here (no account the app holds that has such a list): Jellyfin (favourites live on
//  each server, and the app keeps no Jellyfin user session outside Live TV), TMDB (its
//  watchlist needs a TMDB user session the app does not sign in to), soap4.me (not a
//  connected source yet).
//

import Foundation
import OSLog

@MainActor
enum BookmarkSourceMirror {

  nonisolated private static let log = Logger(subsystem: "com.soda.kinopub", category: "bookmarks")

  /// The last change sent per title. Each waits for the one before it, so a quick add
  /// then remove reaches the watchlists in that order and they end as the list does.
  private static var chains: [Int: Task<Void, Never>] = [:]

  /// Copies one change of the local list to every signed-in source.
  static func mirror(_ bookmark: LocalBookmark) {
    guard let external = ExternalTitle(itemID: bookmark.itemID) else { return }
    let adding = !bookmark.removed
    let toTrakt = TraktAccount.shared.isSignedIn
    let plexToken = PlexAccount.storedToken
    guard toTrakt || plexToken != nil else { return }
    let previous = chains[bookmark.itemID]
    let task = Task {
      await previous?.value
      if toTrakt { await trakt(external, adding: adding) }
      if let plexToken { await plex(external, adding: adding, token: plexToken) }
    }
    chains[bookmark.itemID] = task
    Task {
      await task.value
      if chains[bookmark.itemID] == task { chains[bookmark.itemID] = nil }
    }
  }

  // MARK: - Trakt

  /// `POST /sync/watchlist` (or `/remove`) by TMDB id.
  private static func trakt(_ title: ExternalTitle, adding: Bool) async {
    guard let token = await TraktAccount.shared.validAccessToken(),
          let clientID = TraktAccount.clientID else { return }
    var request = URLRequest(url: URL(string: "https://api.trakt.tv/sync/watchlist\(adding ? "" : "/remove")")!)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("2", forHTTPHeaderField: "trakt-api-version")
    request.setValue(clientID, forHTTPHeaderField: "trakt-api-key")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let body = [title.isSeries ? "shows" : "movies": [["ids": ["tmdb": title.tmdbID]]]]
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    let status = (try? await URLSession.shared.data(for: request))
      .flatMap { ($0.1 as? HTTPURLResponse)?.statusCode } ?? 0
    log.info("trakt watchlist \(adding ? "add" : "remove", privacy: .public) \(title.tmdbKey, privacy: .public) status=\(status)")
  }

  // MARK: - Plex

  /// The title's Plex key from its TMDB id (`library/metadata/matches`, as `PlexSource`
  /// does by IMDb id), then `PUT actions/addToWatchlist` / `removeFromWatchlist`.
  nonisolated private static func plex(_ title: ExternalTitle, adding: Bool, token: String) async {
    var matches = URLComponents(string: "https://metadata.provider.plex.tv/library/metadata/matches")!
    matches.queryItems = [URLQueryItem(name: "type", value: title.isSeries ? "2" : "1"),
                          URLQueryItem(name: "guid", value: "tmdb://\(title.tmdbID)")]
    guard let answer = try? await URLSession.shared.data(for: plexRequest(matches.url!, method: "GET", token: token)),
          let key = ratingKey(in: answer.0) else {
      log.info("plex watchlist: no match for \(title.tmdbKey, privacy: .public)")
      return
    }
    var action = URLComponents(string: "https://discover.provider.plex.tv/actions/\(adding ? "addToWatchlist" : "removeFromWatchlist")")!
    action.queryItems = [URLQueryItem(name: "ratingKey", value: key)]
    let status = (try? await URLSession.shared.data(for: plexRequest(action.url!, method: "PUT", token: token)))
      .flatMap { ($0.1 as? HTTPURLResponse)?.statusCode } ?? 0
    log.info("plex watchlist \(adding ? "add" : "remove", privacy: .public) \(title.tmdbKey, privacy: .public) status=\(status)")
  }

  nonisolated private static func plexRequest(_ url: URL, method: String, token: String) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Piratic", forHTTPHeaderField: "X-Plex-Product")
    request.setValue(PlexAccount.clientIdentifier, forHTTPHeaderField: "X-Plex-Client-Identifier")
    request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
    return request
  }

  /// `MediaContainer.Metadata[0].ratingKey` of a matches answer.
  nonisolated static func ratingKey(in data: Data) -> String? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let container = root["MediaContainer"] as? [String: Any],
          let first = (container["Metadata"] as? [[String: Any]])?.first,
          let key = first["ratingKey"] as? String, !key.isEmpty else { return nil }
    return key
  }
}
