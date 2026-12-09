//
//  CoverArtwork.swift
//  PiraticUI
//
//  Appearance › Covers and images. Unset, covers are Russian; English only when the
//  viewer picks it. The interface language does not change it.
//
//  "In Russian" replaces kino.pub's vertical covers when the title has a Kinopoisk
//  id. `big` and `medium` (what Apple TV asks for — about 667 pt wide) become
//  https://kinopoiskapiunofficial.tech/images/posters/kp/{id}.jpg (667×1000).
//  `small` becomes kp_small (360×540), and only a request that already asked for
//  small takes that file. Wide stills are a different picture and stay kino.pub's.
//  The stored poster URL stays the kino.pub one, so switching back does not need
//  a refetch.
//
//  The configured worker selects the title's poster or wide cover in the preferred
//  language and resizes the selected source to the requested width. A KinoPub file
//  remains available during a worker outage.
//

import Foundation
import Synchronization
import PiraticMetadata
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

public enum CoverArtworkLanguage: String, CaseIterable, Identifiable, Sendable {
  case english
  case russian

  public var id: String { rawValue }

  public var titleKey: String {
    switch self {
    case .english: return "In English"
    case .russian: return "In Russian"
    }
  }
}

public enum CoverArtworkPreferences {
  public static let languageKey = "appearance.coverLanguage"
  public static let didChange = Notification.Name("piratic.coverArtworkLanguage")

  /// The stored choice, or the language default when the viewer has not picked.
  public static var language: CoverArtworkLanguage {
    if let raw = UserDefaults.standard.string(forKey: languageKey),
       let value = CoverArtworkLanguage(rawValue: raw) {
      return value
    }
    return inferredDefault
  }

  /// Russian unless the viewer picked English in Settings (Sasha 2026-11-29: kino.pub is
  /// Russian, English only when asked). The interface or device language is not read: an
  /// iPad on an English system with the app in Russian asked for English covers.
  public static var inferredDefault: CoverArtworkLanguage { .russian }

  public static func set(_ language: CoverArtworkLanguage) {
    guard UserDefaults.standard.string(forKey: languageKey) != language.rawValue else { return }
    UserDefaults.standard.set(language.rawValue, forKey: languageKey)
    NotificationCenter.default.post(name: didChange, object: nil)
  }
}

public enum CoverArtwork {
  public static let didRefreshTitle = Notification.Name("piratic.coverArtworkTitle")
  private static let revisionsKey = "artwork.titleEdits"
  private static let revisions = Mutex(
    UserDefaults.standard.dictionary(forKey: revisionsKey) as? [String: String] ?? [:]
  )

  /// Bypass the cached discovery response for the edited title, including on cards
  /// created after the edit. The worker supplies its own revision for the image bytes.
  @MainActor
  public static func refreshTitle(_ id: Int) {
    // UserDefaults is written after the lock is let go: a write posts
    // `UserDefaults.didChangeNotification` synchronously, and nothing that runs observers
    // may happen while a lock the main thread reads cards through is held.
    let table = revisions.withLock {
      $0[String(id)] = UUID().uuidString
      return $0
    }
    UserDefaults.standard.set(table, forKey: revisionsKey)
    NotificationCenter.default.post(name: didRefreshTitle, object: id)
  }

  /// The title's current edit token, or nil when its pictures were never changed.
  static func revision(forTitle id: Int) -> String? {
    revisions.withLock { $0[String(id)] }
  }

  // MARK: - Picks made anywhere

  private static let editsSinceKey = "artwork.workerEditsSince"
  private static let syncing = Mutex(false)

  /// Reads the worker's list of titles whose pictures an admin changed since the last
  /// read, and gives each one the worker's token (`w{ms}`, the same on every device), so
  /// a pick made on the Mac reaches the iPhone's hero, banner and cards on its next launch
  /// or return to the foreground. The pick itself always lived on the worker; what stayed
  /// behind was each device's cached file (Sasha 2026-11-29).
  public static func syncWorkerEdits() async {
    guard let base = worker.withLock({ $0?.route.baseURL }) else { return }
    guard syncing.withLock({ busy in
      if busy { return false }
      busy = true
      return true
    }) else { return }
    defer { syncing.withLock { $0 = false } }

    let since = UserDefaults.standard.object(forKey: editsSinceKey) as? Int64 ?? 0
    var components = URLComponents(url: base.appendingPathComponent("v1/artwork/edits"),
                                   resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "since", value: String(since))]
    guard let url = components?.url else { return }
    var request = URLRequest(url: url)
    request.timeoutInterval = 15
    struct Body: Decodable { let edits: [[Int64]] }
    guard let (data, response) = try? await URLSession.shared.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let body = try? JSONDecoder().decode(Body.self, from: data) else { return }
    let edits = body.edits.compactMap { pair -> (Int, Int64)? in
      pair.count == 2 ? (Int(pair[0]), pair[1]) : nil
    }
    guard !edits.isEmpty else { return }
    // The deadlock behind two launch watchdog kills on the iPhone (0x8BADF00D,
    // 2026-11-30 and 2026-12-01): this ran `UserDefaults.set` inside the lock, the
    // write's change notification waited for the main thread, and the main thread was
    // building Home's card menus through `refreshedURL`, waiting for this lock. Copy the
    // table out under the lock; write it after.
    let (changed, table): ([Int], [String: String]) = revisions.withLock { table in
      var changed: [Int] = []
      for (id, at) in edits {
        let token = "w\(at)"
        guard table[String(id)] != token else { continue }
        table[String(id)] = token
        changed.append(id)
      }
      return (changed, table)
    }
    if !changed.isEmpty { UserDefaults.standard.set(table, forKey: revisionsKey) }
    UserDefaults.standard.set(edits.map(\.1).max() ?? since, forKey: editsSinceKey)
    guard !changed.isEmpty else { return }
    await MainActor.run {
      for id in changed { NotificationCenter.default.post(name: didRefreshTitle, object: id) }
    }
  }

  /// `url` with the title's edit token, so a picture an admin changed is fetched anew under
  /// a new address. For the routes built outside the card (a TMDB-only title's hero and
  /// cards, keyed by its stand-in id).
  public static func editedURL(_ url: URL?, titleID id: Int) -> URL? {
    refreshedURL(url, id: id).flatMap(URL.init(string:)) ?? url
  }

  private static func refreshedURL(_ url: URL?, id: Int) -> String? {
    guard let url else { return nil }
    guard let revision = revisions.withLock({ $0[String(id)] }),
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return url.absoluteString
    }
    components.queryItems = (components.queryItems ?? []) + [
      URLQueryItem(name: "edit", value: revision)
    ]
    return components.url?.absoluteString ?? url.absoluteString
  }

  private struct Worker: Sendable {
    let route: TitleImageRoute
    let pixelWidth: Int
    let widePixelWidth: Int
  }

  /// Read from cell configuration on any thread; written once at launch.
  private static let worker = Mutex<Worker?>(nil)

  /// Turns the worker's poster route on for every ``MediaCard/coverURL``. `pixelWidth` is
  /// the one width every poster asks for, so the grid, the banner, the peek and Top Shelf
  /// share one URL (and one cache entry) per title. A route with no base URL turns it off.
  /// `widePixelWidth` is the same for wide title cards (Continue Watching, History).
  public static func configureWorker(_ route: TitleImageRoute, pixelWidth: Int,
                                     widePixelWidth: Int = 0) {
    worker.withLock {
      $0 = route.isConfigured
        ? Worker(route: route, pixelWidth: pixelWidth,
                 widePixelWidth: widePixelWidth > 0 ? widePixelWidth : pixelWidth)
        : nil
    }
    guard route.isConfigured else { return }
    startSyncingWorkerEdits()
  }

  private static let foregroundObserver = Mutex<NSObjectProtocol?>(nil)
  private static let lastSync = Mutex<Date?>(nil)
  /// Activation on the Mac fires on every window focus; once a minute is plenty.
  private static let syncInterval: TimeInterval = 60

  /// Asks for edits now and each time the app comes back to the foreground.
  private static func startSyncingWorkerEdits() {
    foregroundObserver.withLock { observer in
      guard observer == nil else { return }
#if os(macOS)
      let name = NSApplication.didBecomeActiveNotification
#elseif canImport(UIKit)
      let name = UIApplication.willEnterForegroundNotification
#endif
      observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
        Task { await syncWorkerEditsIfDue() }
      }
    }
    Task { await syncWorkerEditsIfDue() }
  }

  private static func syncWorkerEditsIfDue() async {
    let due = lastSync.withLock { last in
      let now = Date()
      if let last, now.timeIntervalSince(last) < syncInterval { return false }
      last = now
      return true
    }
    if due { await syncWorkerEdits() }
  }

  /// The worker's URL for a wide card that shows the title's kino.pub wide cover: cover in
  /// the cover language → textless backdrop → that kino.pub wide (Sasha, 2026-11-26).
  /// Nil for episode stills and anything that is not a kino.pub `/item/wide/` file.
  static func workerWideURL(for card: MediaCard) -> String? {
    guard let landscape = card.landscapeImageURL, landscape.contains("/item/wide/"),
          let worker = worker.withLock({ $0 }), card.itemID > 0 else { return nil }
    let route = TitleImageRoute(baseURL: worker.route.baseURL, language: coverLanguageCode)
    let url = route.wideCard(kinopubID: card.itemID, imdb: card.imdbID, kinopoisk: card.kinopoiskID,
                             width: worker.widePixelWidth)
    return refreshedURL(url, id: card.itemID)
  }

  /// The same wide chain by the title id alone, for a card whose poster is no kino.pub
  /// file to derive `/item/wide/` from (the worker's poster route, a stored Kinopoisk
  /// one-sheet — downloads). Nil with no worker or no title id.
  static func workerWideURL(kinopubID id: Int, imdb: Int? = nil, kinopoisk: Int? = nil) -> String? {
    guard let worker = worker.withLock({ $0 }), id > 0 else { return nil }
    let route = TitleImageRoute(baseURL: worker.route.baseURL, language: coverLanguageCode)
    let url = route.wideCard(kinopubID: id, imdb: imdb, kinopoisk: kinopoisk, width: worker.widePixelWidth)
    return refreshedURL(url, id: id)
  }

  private static var coverLanguageCode: String {
    CoverArtworkPreferences.language == .english ? "en" : "ru"
  }

  /// The worker's poster URL for a title's vertical cover, in the cover language. Nil
  /// with no worker, no title id, or art that is not the title's own vertical cover.
  static func workerPosterURL(for card: MediaCard) -> String? {
    guard isTitlePoster(card.posterURL) else { return nil }
    return workerPosterURL(kinopubID: card.itemID, imdb: card.imdbID, kinopoisk: card.kinopoiskID)
  }

  /// The worker's poster for kino.pub title `id` in the cover language, at the card width,
  /// with the title's edit token: the one request every page uses for that title's cover.
  /// Nil with no worker or no title id.
  public static func workerPosterURL(kinopubID id: Int, imdb: Int? = nil, kinopoisk: Int? = nil) -> String? {
    guard let worker = worker.withLock({ $0 }), id > 0 else { return nil }
    let route = TitleImageRoute(baseURL: worker.route.baseURL, language: coverLanguageCode)
    let url = route.poster(kinopubID: id, imdb: imdb, kinopoisk: kinopoisk, width: worker.pixelWidth)
    return refreshedURL(url, id: id)
  }

  /// A title's own vertical cover: a kino.pub one, the worker's poster route, or a
  /// Kinopoisk one-sheet older builds stored (downloads). Each goes through the worker's
  /// poster route by the title id, never painted as it is.
  static func isTitlePoster(_ url: String) -> Bool {
    tier(ofKinopubPoster: url) != nil
      || url.contains("/img/poster/by/kinopub/")
      || url.contains("kinopoiskapiunofficial.tech/images/posters/")
  }

  /// A kino.pub vertical cover as the worker's poster route for its title (TMDB in the
  /// cover language first, the worker's ladder after it). Anything else — wide art, no
  /// worker, a URL without a title id — comes back unchanged.
  ///
  /// Never the Kinopoisk file itself: for new titles and series Kinopoisk did not make,
  /// that is the English one-sheet with English labels (Sasha, «Раскопки», 2026-12-07).
  /// That is why posters come from TMDB through the worker.
  public static func resolve(url: String, kinopoiskID: Int?) -> String {
    guard tier(ofKinopubPoster: url) != nil, let id = kinopubID(ofPoster: url),
          let worker = workerPosterURL(kinopubID: id, kinopoisk: kinopoiskID) else { return url }
    return worker
  }

  /// `129352` from `…/poster/item/medium/129352.jpg`.
  static func kinopubID(ofPoster url: String) -> Int? {
    guard let path = URL(string: url)?.path else { return nil }
    let name = (path as NSString).lastPathComponent
    return Int((name as NSString).deletingPathExtension)
  }

  public enum Tier {
    case regular
    case small
  }

  static func tier(ofKinopubPoster url: String) -> Tier? {
    if url.contains("/item/small/") { return .small }
    if url.contains("/item/medium/") || url.contains("/item/big/") { return .regular }
    return nil
  }
}

public extension MediaCard {
  /// Vertical cover to decode: the worker's poster route when it is configured, else
  /// kino.pub's own file. Never a Kinopoisk file (English one-sheets for new titles). Landscape cards keep `landscapeImageURL`.
  var coverURL: String {
    if let worker = CoverArtwork.workerPosterURL(for: self) { return worker }
    // A TMDB-only title (stand-in id ≤ -1e9): its worker route carries the edit token too.
    guard itemID <= -1_000_000_000 else { return directCoverURL }
    return CoverArtwork.editedURL(URL(string: directCoverURL), titleID: itemID)?.absoluteString ?? directCoverURL
  }

  /// What a wide card draws first: the worker's cover › backdrop › wide chain for a
  /// title's wide cover, else `landscapeImageURL` as it is (an episode still).
  var landscapeArtworkURL: String? {
    CoverArtwork.workerWideURL(for: self) ?? landscapeImageURL
  }

  /// The cover without the card's own worker route: kino.pub's file, or the worker's
  /// route when `posterURL` names one (never a Kinopoisk file).
  var directCoverURL: String {
    CoverArtwork.resolve(url: posterURL, kinopoiskID: kinopoiskID)
  }
}

public extension MediaCard {
  /// Pictures a card's artwork tries, in order: the next one only when the one before
  /// failed, with the plain plate under the wait — one picture per tile, the same
  /// ladder as tvOS (`TVUIKitMediaItemRail`, Sasha 2026-11-21).
  ///
  /// The vertical cover uses the same request wherever a title is shown.
  /// A wide card: unique still → kino.pub thumb on 404 (KP-23) → series backdrop.
  var artworkLadder: [URL] {
    isLandscape
      ? Self.ladder([landscapeArtworkURL ?? posterURL, landscapeImageURL, fallbackLandscapeURL, backdropURL])
      : coverLadder
  }

  /// Kinopoisk is resolved inside the worker, which excludes its no-poster image.
  /// Without a worker, `coverURL` is kino.pub's own file.
  var coverLadder: [URL] {
    Self.ladder([coverURL, posterURL])
  }

  private static func ladder(_ strings: [String?]) -> [URL] {
    var ladder: [URL] = []
    for string in strings {
      guard let string, !string.isEmpty, let url = URL(string: string),
            !ladder.contains(url) else { continue }
      ladder.append(url)
    }
    return ladder
  }
}
