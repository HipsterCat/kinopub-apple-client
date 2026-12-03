//
//  WatchMarkOutbox.swift
//  Piratic
//
//  kino.pub's marktime (`/v1/watching/marktime`) through a small durable outbox, so a
//  position the server did not take is sent again instead of lost (scout findings
//  #46/#49). The player used to fire each mark and only log a failure: a dropped
//  connection, a sleeping Wi-Fi or the app quitting mid-request lost the last minutes
//  of progress on every other device.
//
//  One pending mark per item (title + season + video); a newer position replaces an
//  older one. The file is written before the request goes out, so a mark survives the
//  app being killed and is sent at the next launch or return to the foreground.
//

import Foundation
import OSLog
import PiraticLogging

actor WatchMarkOutbox {
  static let shared = WatchMarkOutbox()

  struct Mark: Codable, Equatable, Sendable {
    let id: Int
    let season: Int?
    let video: Int?
    var time: Int
    var queuedAt: Date
    var attempts: Int
    /// Not sent again before this (a failed send backs off). Absent in older files.
    var notBefore: Date?

    var key: String { Self.key(id: id, season: season, video: video) }

    static func key(id: Int, season: Int?, video: Int?) -> String { "\(id):\(season ?? 0):\(video ?? 0)" }
  }

  /// Marks older than this are dropped unsent: by then the viewer has watched elsewhere.
  static let maxAge: TimeInterval = 7 * 24 * 3600
  /// After this many failed sends a mark is given up (a request the server keeps refusing).
  static let maxAttempts = 20
  /// Bound on the file: the oldest go first.
  static let capacity = 50
  /// Between two marks of one flush: a backlog goes out at a person's pace, not as a
  /// burst of marktime calls (2026-12-03, after the kino.pub ban).
  static let flushSpacing: Duration = .seconds(2)

  /// After the n-th failed send: 1, 2, 4… minutes, at most six hours.
  static func backoff(afterAttempts attempts: Int) -> TimeInterval {
    min(60 * pow(2, Double(max(attempts - 1, 0))), 6 * 3600)
  }

  private let fileURL: URL
  private let clock: @Sendable () -> Date
  private var pending: [String: Mark]
  private var flushing = false

  init(fileURL: URL = WatchMarkOutbox.defaultFileURL, clock: @escaping @Sendable () -> Date = Date.init) {
    self.fileURL = fileURL
    self.clock = clock
    self.pending = Self.load(from: fileURL)
  }

  static var defaultFileURL: URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("watch-mark-outbox.json")
  }

  var pendingMarks: [Mark] { pending.values.sorted { $0.queuedAt < $1.queuedAt } }

  /// Queues `time` for the item (replacing an older pending position) and sends it.
  func send(id: Int, time: Int, video: Int?, season: Int?,
            using service: UserActionsService, now: Date = Date()) async {
    // A newer position for an item still backing off keeps its back-off: playback marks
    // every 30 s, and each one starting over at attempt 1 would undo it.
    let previous = pending[Mark.key(id: id, season: season, video: video)]
    let mark = Mark(id: id, season: season, video: video, time: time, queuedAt: now,
                    attempts: previous?.attempts ?? 0, notBefore: previous?.notBefore)
    pending[mark.key] = mark
    trim()
    save()
    if let notBefore = mark.notBefore, notBefore > now { return }
    let drain = drains
    await deliver(mark, using: service)
    // A mark that went through means the network is back: send whatever waited — unless
    // the session changed meanwhile (the backlog then waits for MainView's gated flush).
    if pending[mark.key] == nil, drain == drains { await flush(using: service, now: now) }
  }

  /// Sends every pending mark, oldest first. Called at launch, on return to the
  /// foreground and after a mark goes through.
  func flush(using service: UserActionsService, now: Date = Date()) async {
    guard !flushing else { return }
    flushing = true
    defer { flushing = false }
    let expired = pending.values.filter { now.timeIntervalSince($0.queuedAt) > Self.maxAge }
    for mark in expired { pending[mark.key] = nil }
    if !expired.isEmpty { save() }
    var sentAny = false
    let drain = drains
    // The caller's `now` may differ from the clock (tests, a delayed flush): later checks
    // use `now` moved on by the time this flush has actually spent waiting.
    let startedAt = clock()
    for mark in pendingMarks {
      // Backing off after a failure: neither this one nor the rest yet.
      if let notBefore = mark.notBefore, notBefore > now { break }
      if sentAny { try? await Task.sleep(for: Self.flushSpacing) }
      // A newer position may have replaced or sent this one during the wait.
      guard drain == drains else { break }
      guard let current = pending[mark.key], current.time == mark.time else { continue }
      // A send of the same position may have failed meanwhile and set a new deadline.
      let elapsedNow = now.addingTimeInterval(clock().timeIntervalSince(startedAt))
      if let notBefore = current.notBefore, notBefore > elapsedNow { break }
      await deliver(current, using: service)
      sentAny = true
      // Still failing: the network or the session is down, the rest would fail too.
      if pending[mark.key] != nil { break }
    }
  }

  /// A different account signed in: the queued positions are the previous viewer's and
  /// must not be written into the new one.
  func clear() {
    pending = [:]
    // A request already out belongs to the old account: its answer must not touch
    // whatever the new one queues meanwhile (`deliver` checks this).
    resets &+= 1
    save()
  }

  private var resets = 0
  /// Bumped when the session ends: a drain running then stops before its next send
  /// (the request layer would use whatever token is current by then). The queue stays.
  private var drains = 0

  func stopRunningDrain() { drains &+= 1 }

  /// The back-off counts from when the request failed (`clock()`), not from when the
  /// send or flush began: a slow failure must not use up its own wait.
  private func deliver(_ mark: Mark, using service: UserActionsService) async {
    let startedAt = resets
    do {
      try await service.markWatch(id: mark.id, time: mark.time, video: mark.video, season: mark.season)
      guard resets == startedAt else { return }
      // Only the position that was sent leaves: a newer one queued meanwhile stays.
      if pending[mark.key]?.time == mark.time { pending[mark.key] = nil }
      save()
    } catch {
      Logger.app.error("Watch mark not saved, kept for retry: \(error)")
      // A newer position for the same item may have replaced this one meanwhile: it
      // takes the back-off, or ticks during an outage would each go out at once.
      guard resets == startedAt, var stored = pending[mark.key] else { return }
      stored.attempts += 1
      // A little jitter, so marks from several devices do not come back in step.
      let wait = Self.backoff(afterAttempts: stored.attempts) * Double.random(in: 0.85...1)
      stored.notBefore = clock().addingTimeInterval(wait)
      pending[mark.key] = stored.attempts >= Self.maxAttempts ? nil : stored
      save()
    }
  }

  private func trim() {
    guard pending.count > Self.capacity else { return }
    for mark in pendingMarks.prefix(pending.count - Self.capacity) { pending[mark.key] = nil }
  }

  private func save() {
    do {
      if pending.isEmpty {
        try? FileManager.default.removeItem(at: fileURL)
        return
      }
      try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                              withIntermediateDirectories: true)
      let data = try JSONEncoder().encode(Array(pending.values))
      try data.write(to: fileURL, options: .atomic)
    } catch {
      Logger.app.error("Watch mark outbox not written: \(error)")
    }
  }

  private static func load(from url: URL) -> [String: Mark] {
    guard let data = try? Data(contentsOf: url),
          let marks = try? JSONDecoder().decode([Mark].self, from: data) else { return [:] }
    return Dictionary(marks.map { ($0.key, $0) }, uniquingKeysWith: { a, b in a.queuedAt > b.queuedAt ? a : b })
  }
}
