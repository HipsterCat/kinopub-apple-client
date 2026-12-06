//
//  KinopubServiceStatus.swift
//  KinoPubBackend
//
//  Кинопаб's own status page (https://kinopub.online), read through the worker's
//  `/v1/status/kinopub` (piratic-watch workers/tmdb-proxy/src/kinopubstatus.js), so an
//  error screen can say «у Кинопаба сбой API с 23:01» instead of a bare 502 — on
//  2026-12-06 every mirror answered 502 for an hour and nothing in the app said why.
//

import Foundation
import Synchronization

/// What kinopub.online says right now.
public struct KinopubServiceStatus: Decodable, Sendable, Equatable {
  public struct Ongoing: Decodable, Sendable, Equatable {
    /// The page's component name: `API`, `Site`, `CDN`, `Private Mirrors`.
    public let component: String
    public let since: Date
  }
  public struct Outage: Decodable, Sendable, Equatable {
    public let component: String
    public let start: Date
    /// Nil while it is still on.
    public let end: Date?
  }

  public let page: URL
  public let checkedAt: Date
  public let operational: Bool
  public let ongoing: [Ongoing]
  /// Last week, newest first.
  public let recent: [Outage]

  /// The outage that matters to API requests, if one is on: `API` itself, else the
  /// mirrors (every host but the main ones), else anything.
  public var apiOutage: Ongoing? {
    ongoing.first { $0.component == "API" }
      ?? ongoing.first { $0.component.localizedCaseInsensitiveContains("mirror") }
  }

  public static func decode(_ data: Data) throws -> KinopubServiceStatus {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(KinopubServiceStatus.self, from: data)
  }
}

/// Reads the status at most once a minute and keeps the last answer for synchronous
/// readers (error messages). Asked when every API host answered 502–504, and by
/// Settings when shown. One small JSON from our own worker — never kino.pub itself.
public final class KinopubStatusMonitor: Sendable {
  public static let shared = KinopubStatusMonitor()

  public static let endpoint = URL(string: "https://api.piratic.app/v1/status/kinopub")!
  /// The page itself, for a link.
  public static let pageURL = URL(string: "https://kinopub.online")!
  /// Posted on the main queue when a new answer arrives.
  public static let didChangeNotification = Notification.Name("KinopubStatusMonitor.didChange")

  private struct State {
    var status: KinopubServiceStatus?
    var lastAsked: Date?
    var inFlight = false
  }
  private let state = Mutex(State())
  private let minimumInterval: TimeInterval = 60
  private let session: URLSession

  init(session: URLSession = .shared) {
    self.session = session
  }

  /// The last answer, if it is not stale (older than 10 minutes says nothing about now).
  public var current: KinopubServiceStatus? {
    state.withLock { s in
      guard let status = s.status, let asked = s.lastAsked,
            Date().timeIntervalSince(asked) < 600 else { return nil }
      return status
    }
  }

  /// Fetches unless an answer under a minute old is at hand (or `force`).
  @discardableResult
  public func refresh(force: Bool = false) async -> KinopubServiceStatus? {
    let go: Bool = state.withLock { s in
      if s.inFlight { return false }
      if !force, let asked = s.lastAsked, Date().timeIntervalSince(asked) < minimumInterval { return false }
      s.inFlight = true
      return true
    }
    guard go else { return state.withLock { $0.status } }
    var request = URLRequest(url: Self.endpoint)
    request.timeoutInterval = 10
    let status: KinopubServiceStatus?
    do {
      let (data, response) = try await session.data(for: request)
      let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
      status = ok ? try KinopubServiceStatus.decode(data) : nil
    } catch {
      status = nil
    }
    state.withLock { s in
      s.inFlight = false
      s.lastAsked = Date()
      s.status = status
    }
    await MainActor.run {
      NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }
    return status
  }
}
