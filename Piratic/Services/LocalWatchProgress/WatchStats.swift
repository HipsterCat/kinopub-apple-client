//
//  WatchStats.swift
//  Piratic
//
//  **How much the viewer has watched**, measured by the player itself, and how much time
//  speed and skips saved them (Sasha, 2026-12-01, after a podcast app's listening stats).
//
//  Two pieces, both plain values so they can be tested without a player:
//
//  - `WatchStatsBucket`: the counters. One per day and one per title per year, so the
//    profile's total, a heatmap, streaks, a month chart and top titles all come out of the
//    same ledger later without a second store.
//  - `WatchTimeMeter`: turns the playhead's ticks into those counters. Watched time is
//    content advanced ÷ rate — what a clock on the wall would show — so a stall, a pause or
//    an app in the background adds nothing, and 1.5× speed counts the minutes actually
//    spent. A jump in the playhead is a seek, never watching.
//
//  Kept apart from `LocalWatchProgressStore` on purpose: that one is a purgeable cache of
//  resume points; this is the viewer's own history and syncs through iCloud
//  (`WatchStatsStore`).
//

import Foundation

// MARK: - Counters

/// Seconds and counts for one day, one title, or everything. Short JSON keys: every
/// device's ledger lives in the 1 MB iCloud key-value store.
struct WatchStatsBucket: Codable, Equatable, Sendable {
  /// Wall-clock seconds spent watching.
  var watched: Double = 0
  /// Seconds of the video that went by (`watched` × speed).
  var content: Double = 0
  /// Seconds faster than 1× saved.
  var savedBySpeed: Double = 0
  /// Seconds jumped by Skip: openings, recaps, credits (`PlaybackSkip`).
  var savedBySkips: Double = 0
  /// Seconds jumped forward by hand. Kept apart: a scrub past a scene the viewer
  /// wanted to miss is saved time, a jump to where they left off elsewhere is not.
  var seekedForward: Double = 0
  /// Films and episodes played to the end (or skipped past the final credits).
  var finished: Int = 0
  /// Last time anything was added — orders titles, dates a ledger.
  var lastAt: Date?

  /// Speed and Skip. Forward seeks are stored, not counted: see `seekedForward`.
  var saved: Double { savedBySpeed + savedBySkips }

  var isEmpty: Bool {
    watched <= 0 && content <= 0 && savedBySpeed <= 0 && savedBySkips <= 0
      && seekedForward <= 0 && finished == 0
  }

  mutating func add(_ other: WatchStatsBucket) {
    watched += other.watched
    content += other.content
    savedBySpeed += other.savedBySpeed
    savedBySkips += other.savedBySkips
    seekedForward += other.seekedForward
    finished += other.finished
    if let at = other.lastAt, lastAt.map({ at > $0 }) ?? true {
      lastAt = at
    }
  }

  static func + (lhs: WatchStatsBucket, rhs: WatchStatsBucket) -> WatchStatsBucket {
    var sum = lhs
    sum.add(rhs)
    return sum
  }

  private enum CodingKeys: String, CodingKey {
    case watched = "w"
    case content = "c"
    case savedBySpeed = "sp"
    case savedBySkips = "sk"
    case seekedForward = "sf"
    case finished = "f"
    case lastAt = "at"
  }

  init(watched: Double = 0, content: Double = 0, savedBySpeed: Double = 0, savedBySkips: Double = 0,
       seekedForward: Double = 0, finished: Int = 0, lastAt: Date? = nil) {
    self.watched = watched
    self.content = content
    self.savedBySpeed = savedBySpeed
    self.savedBySkips = savedBySkips
    self.seekedForward = seekedForward
    self.finished = finished
    self.lastAt = lastAt
  }

  /// Every field optional on the way in: a ledger written by a newer build with a field
  /// this one lacks, or an older one without a new field, still reads.
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    watched = try c.decodeIfPresent(Double.self, forKey: .watched) ?? 0
    content = try c.decodeIfPresent(Double.self, forKey: .content) ?? 0
    savedBySpeed = try c.decodeIfPresent(Double.self, forKey: .savedBySpeed) ?? 0
    savedBySkips = try c.decodeIfPresent(Double.self, forKey: .savedBySkips) ?? 0
    seekedForward = try c.decodeIfPresent(Double.self, forKey: .seekedForward) ?? 0
    finished = try c.decodeIfPresent(Int.self, forKey: .finished) ?? 0
    lastAt = try c.decodeIfPresent(Date.self, forKey: .lastAt)
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    // Whole seconds are plenty and keep the stored JSON small.
    try c.encode(watched.rounded(), forKey: .watched)
    try c.encode(content.rounded(), forKey: .content)
    if savedBySpeed > 0 { try c.encode(savedBySpeed.rounded(), forKey: .savedBySpeed) }
    if savedBySkips > 0 { try c.encode(savedBySkips.rounded(), forKey: .savedBySkips) }
    if seekedForward > 0 { try c.encode(seekedForward.rounded(), forKey: .seekedForward) }
    if finished > 0 { try c.encode(finished, forKey: .finished) }
    try c.encodeIfPresent(lastAt, forKey: .lastAt)
  }
}

// MARK: - One device's ledger

/// Everything one device has measured. Each device writes only its own ledger, so iCloud
/// never has two writers for one value and the totals are a plain sum.
struct WatchStatsLedger: Codable, Equatable, Sendable {
  static let currentVersion = 1

  var version: Int = Self.currentVersion
  /// For a human reading the store («iPhone», «Apple TV»), never for logic.
  var deviceName: String = ""
  /// Per local calendar day, `yyyy-MM-dd` in the time zone the viewer watched in.
  var days: [String: WatchStatsBucket] = [:]
  /// Per year (`yyyy`), per title id (kino.pub's): top titles for a year or all time.
  var titles: [String: [Int: WatchStatsBucket]] = [:]
  /// TV channels and trailers, each one running bucket, kept out of `days` and `titles`:
  /// the profile's total is films and series.
  var live = WatchStatsBucket()
  var trailers = WatchStatsBucket()

  init() {}

  /// Every field optional, as for the buckets: another build's ledger still reads.
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
    deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
    days = try c.decodeIfPresent([String: WatchStatsBucket].self, forKey: .days) ?? [:]
    titles = try c.decodeIfPresent([String: [Int: WatchStatsBucket]].self, forKey: .titles) ?? [:]
    live = try c.decodeIfPresent(WatchStatsBucket.self, forKey: .live) ?? WatchStatsBucket()
    trailers = try c.decodeIfPresent(WatchStatsBucket.self, forKey: .trailers) ?? WatchStatsBucket()
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(version, forKey: .version)
    try c.encode(deviceName, forKey: .deviceName)
    try c.encode(days, forKey: .days)
    try c.encode(titles, forKey: .titles)
    if !live.isEmpty { try c.encode(live, forKey: .live) }
    if !trailers.isEmpty { try c.encode(trailers, forKey: .trailers) }
  }

  private enum CodingKeys: String, CodingKey {
    case version, deviceName, days, titles, live, trailers
  }

  /// Time on a TV channel or a trailer: counted, but apart from films and series.
  mutating func addAside(_ bucket: WatchStatsBucket, live isLive: Bool, at date: Date) {
    guard !bucket.isEmpty else { return }
    var stamped = bucket
    stamped.lastAt = date
    if isLive { live.add(stamped) } else { trailers.add(stamped) }
  }

  var total: WatchStatsBucket {
    days.values.reduce(into: WatchStatsBucket()) { $0.add($1) }
  }

  mutating func add(_ bucket: WatchStatsBucket, itemID: Int?, at date: Date, calendar: Calendar = .current) {
    guard !bucket.isEmpty else { return }
    var stamped = bucket
    stamped.lastAt = date
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    let year = parts.year ?? 0
    let day = String(format: "%04d-%02d-%02d", year, parts.month ?? 0, parts.day ?? 0)
    days[day, default: WatchStatsBucket()].add(stamped)
    if let itemID {
      titles[String(year), default: [:]][itemID, default: WatchStatsBucket()].add(stamped)
    }
  }
}

// MARK: - Meter

/// Turns playhead ticks into a `WatchStatsBucket`. Feed it every few hundred milliseconds
/// while a stream is open; take what it has gathered with `drain()`.
struct WatchTimeMeter: Sendable {
  /// A gap between ticks longer than this is not watching: the app was suspended, the
  /// observer was torn down, a sheet stopped the clock.
  static let maximumTickGap: TimeInterval = 2
  /// How far the playhead may drift from rate × wall time and still count as playing.
  /// Ticks are not exact, and AVPlayer settles its clock after a rate change.
  static let tolerance: TimeInterval = 0.75

  private var last: (media: Double, clock: TimeInterval)?
  /// Set by `noteSkip()`: the next forward jump is a Skip, not a hand seek.
  private var skipPending = false
  private(set) var gathered = WatchStatsBucket()

  init() {}

  /// - Parameters:
  ///   - media: the playhead, seconds.
  ///   - rate: `AVPlayer.rate` — 0 while paused.
  ///   - clock: a monotonic clock in seconds (`ProcessInfo.systemUptime`).
  mutating func tick(media: Double, rate: Float, clock: TimeInterval) {
    guard media.isFinite, clock.isFinite else { last = nil; return }
    defer { last = rate > 0 ? (media, clock) : nil }
    guard rate > 0, let last else { return }

    let wall = clock - last.clock
    guard wall > 0, wall <= Self.maximumTickGap else { return }
    let advanced = media - last.media
    let expected = wall * Double(rate)

    if abs(advanced - expected) <= max(Self.tolerance, expected * 0.5) {
      // Playing. A stall keeps `rate` but not the playhead: nothing is counted.
      let content = max(0, advanced)
      let spent = content / Double(rate)
      gathered.content += content
      gathered.watched += spent
      gathered.savedBySpeed += max(0, content - spent)
    } else if advanced > 0 {
      if skipPending {
        gathered.savedBySkips += advanced
        skipPending = false
      } else {
        gathered.seekedForward += advanced
      }
    }
  }

  /// The player is about to jump for a Skip (opening, recap, credits).
  mutating func noteSkip() {
    skipPending = true
  }

  /// A Skip that ends the title without moving the playhead: the rest is saved.
  mutating func addSkipped(seconds: Double) {
    guard seconds.isFinite, seconds > 0 else { return }
    gathered.savedBySkips += seconds
    skipPending = false
  }

  mutating func addFinished() {
    gathered.finished += 1
  }

  /// The ticks so far are a new stream's business from here on.
  mutating func reset() {
    last = nil
    skipPending = false
  }

  /// What has been gathered since the last drain.
  mutating func drain() -> WatchStatsBucket {
    defer { gathered = WatchStatsBucket() }
    return gathered
  }
}
