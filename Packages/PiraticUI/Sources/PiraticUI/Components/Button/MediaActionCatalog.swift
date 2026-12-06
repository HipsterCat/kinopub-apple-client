//
//  MediaActionCatalog.swift
//  PiraticUI
//
//  Label / chrome / order for media primary-action rows.
//  Copy rules: `docs/product/media-actions.md`.
//

import Foundation
import KinoPubBackend

// MARK: - Identity

public enum MediaActionID: String, Hashable, Sendable, CaseIterable {
  case play
  /// The second version of a film that has several: its own play pill beside Play.
  case playAlternate
  /// The third version, when there is no Trailer pill to take its place in the row.
  case playThird
  /// «+ ещё N»: the versions that did not get a pill. Leads to the rail under the hero.
  case moreVersions
  case markWatched
  case trailer
  case bookmark
  case follow
  case download
  case shuffle
  case more
  /// A title kino.pub does not have: its page elsewhere (TMDB), a secondary pill after
  /// Trailer while «Где смотреть» leads (Sasha, 2026-12-04).
  case openExternal
}

public enum MediaActionChrome: Hashable, Sendable {
  case playPill
  case pill
  case circle
}

/// Download control phase. `downloaded` means the circle is absent — Delete lives in More.
public enum MediaActionDownloadPhase: Equatable, Sendable {
  case idle
  /// Pressed, not running yet: links, skip timings and the size are being fetched. The
  /// circle spins at once, so the press is answered before the network is.
  case preparing
  case downloading(progress: Double)
  case downloaded
}

public struct MediaActionAppearance: Hashable, Identifiable, Sendable {
  public var id: MediaActionID
  public var chrome: MediaActionChrome
  public var systemImage: String
  public var title: String?
  public var progress: Double?
  /// Circle download: a thin ring round the circle with a small pause glyph in the
  /// middle, as the App Store and Music draw one.
  public var circularProgress: Double?
  public var accessibilityLabel: String
  public var isLoading: Bool

  public init(
    id: MediaActionID,
    chrome: MediaActionChrome,
    systemImage: String,
    title: String? = nil,
    progress: Double? = nil,
    circularProgress: Double? = nil,
    accessibilityLabel: String,
    isLoading: Bool = false
  ) {
    self.id = id
    self.chrome = chrome
    self.systemImage = systemImage
    self.title = title
    self.progress = progress
    self.circularProgress = circularProgress
    self.accessibilityLabel = accessibilityLabel
    self.isLoading = isLoading
  }
}

/// One version of a film, as a play button: the name kino.pub gave it (nil when it gave
/// none) and how far into *this* version the viewer is.
public struct MediaActionVersion: Equatable, Sendable {
  public var name: String?
  public var playback: PlaybackButtonContent
  /// The show itself, or one of its halves — not an extra beside it (a song, a short).
  /// Main versions lead the row and Trailer follows them; the extras come after it.
  public var isMain: Bool

  public init(name: String?, playback: PlaybackButtonContent, isMain: Bool = true) {
    self.name = name
    self.playback = playback
    self.isMain = isMain
  }
}

public struct MediaActionContext: Equatable, Sendable {
  public var playback: PlaybackButtonContent
  public var kind: MediaPresentationKind
  public var isSeries: Bool
  public var isBookmarked: Bool
  public var isFollowing: Bool
  public var showsMarkWatched: Bool
  public var showsTrailer: Bool
  public var showsFollow: Bool
  /// `nil` = downloads off for this surface/platform. Otherwise the live phase.
  public var download: MediaActionDownloadPhase?
  public var showsShuffle: Bool
  public var showsMore: Bool
  /// Series ongoing, everything watched, and the next episode of the season kino.pub is
  /// on has a known date → labelled Follow leads.
  public var promoteFollow: Bool
  /// Concert / multi-part choices in number order. Two or more → play pills in place of
  /// Play — three without a Trailer pill, two beside one — and «+ ещё N» for the rest.
  /// Multi-version films (`subtype: multi`) leave this empty: one Play opens the
  /// Choose a Version sheet instead.
  public var versions: [MediaActionVersion]
  /// One Play opens Choose a Version. The capsule names the kind (`Смотреть фильм`),
  /// not the first edition's remaining time — that edition is a row in the sheet.
  public var choosesVersion: Bool
  public var loading: Set<MediaActionID>
  /// How many seasons the show has that we know of — one, and it is the first, drops the
  /// season from the capsule (`EpisodeText`).
  public var seasonCount: Int?
  /// A title kino.pub does not have: Play is this labelled «Где смотреть» pill, beside the
  /// trailer when there is one, and nothing of the library (Sasha, 2026-11-29).
  public var whereToWatchTitle: String?
  /// That pill's glyph when it does something else: «Открыть на TMDB» on a title not out yet
  /// (`openElsewhereGlyph`). Nil is «Где смотреть»'s own.
  public var whereToWatchSystemImage: String?
  /// A title kino.pub does not have that is out: a pill opening its page elsewhere,
  /// after Trailer. Nil when Play itself opens it (not out yet) or there is none.
  public var externalPageTitle: String?
  /// That title's own Bookmarks circle, after the TMDB pill: kept on the device and
  /// synced by iCloud, with or without an account (Sasha, 2026-12-06).
  public var showsBookmark: Bool

  public init(
    playback: PlaybackButtonContent,
    kind: MediaPresentationKind = .fiction,
    isSeries: Bool,
    isBookmarked: Bool = false,
    isFollowing: Bool = false,
    showsMarkWatched: Bool = false,
    showsTrailer: Bool = false,
    showsFollow: Bool = false,
    download: MediaActionDownloadPhase? = nil,
    showsShuffle: Bool = false,
    showsMore: Bool = false,
    promoteFollow: Bool = false,
    versions: [MediaActionVersion] = [],
    choosesVersion: Bool = false,
    loading: Set<MediaActionID> = [],
    seasonCount: Int? = nil,
    whereToWatchTitle: String? = nil,
    whereToWatchSystemImage: String? = nil,
    externalPageTitle: String? = nil,
    showsBookmark: Bool = false
  ) {
    self.playback = playback
    self.kind = kind
    self.isSeries = isSeries
    self.isBookmarked = isBookmarked
    self.isFollowing = isFollowing
    self.showsMarkWatched = showsMarkWatched
    self.showsTrailer = showsTrailer
    self.showsFollow = showsFollow
    self.download = download
    self.showsShuffle = showsShuffle
    self.showsMore = showsMore
    self.promoteFollow = promoteFollow
    self.versions = versions
    self.choosesVersion = choosesVersion
    self.loading = loading
    self.seasonCount = seasonCount
    self.whereToWatchTitle = whereToWatchTitle
    self.whereToWatchSystemImage = whereToWatchSystemImage
    self.externalPageTitle = externalPageTitle
    self.showsBookmark = showsBookmark
  }

  /// Backward-compatible bool for older call sites / tests.
  public var showsDownload: Bool {
    get {
      switch download {
      case .idle, .preparing, .downloading: return true
      case .downloaded, .none: return false
      }
    }
    set {
      if newValue {
        if download == nil || download == .downloaded { download = .idle }
      } else {
        download = nil
      }
    }
  }

  var isMidTitle: Bool {
    if choosesVersion { return false }
    if case .resume = playback { return true }
    return false
  }

  /// Version pills stand where Play would.
  public var showsVersionButtons: Bool {
    versions.count >= 2
  }

  /// How many versions get a pill: three, or two when Trailer is a pill in the row too.
  public var versionPillLimit: Int {
    MediaActionCatalog.versionPillLimit(showsTrailer: showsTrailer)
  }
}

public enum MediaActionCatalog {

  /// Three version pills, or two when Trailer is a pill in the row too.
  public static func versionPillLimit(showsTrailer: Bool) -> Int {
    showsTrailer ? 2 : 3
  }

  public static func row(for context: MediaActionContext) -> [MediaActionAppearance] {
    if let title = context.whereToWatchTitle {
      var row = [MediaActionAppearance(id: .play, chrome: .playPill, systemImage: context.whereToWatchSystemImage ?? whereToWatchGlyph,
                                       title: title, accessibilityLabel: title)]
      // TMDB right after the lead: it is known at once, Trailer comes with the details,
      // so Trailer is added at the end and nothing already shown moves.
      if let page = context.externalPageTitle {
        row.append(MediaActionAppearance(id: .openExternal, chrome: .pill, systemImage: openElsewhereGlyph,
                                         title: page, accessibilityLabel: page))
      }
      // Bookmarks is known at once too, so it stands before the late Trailer.
      if context.showsBookmark { row.append(bookmark(for: context)) }
      if context.showsTrailer { row.append(trailer(for: context)) }
      return row
    }
    if context.promoteFollow {
      return awaitingNextEpisodeRow(for: context)
    }

    var row: [MediaActionAppearance] = playButtons(for: context)

    let mark = context.showsMarkWatched ? markWatched(for: context) : nil
    if let mark, mark.chrome == .pill {
      row.append(mark)
    }
    if context.showsTrailer {
      // The main video, then its trailer, then the extras and «+ ещё» (Sasha, 2026-10-25):
      // a two-minute song between the show and its trailer read as the second thing to watch.
      if context.showsVersionButtons {
        let mainPills = context.versions.prefix(context.versionPillLimit).prefix { $0.isMain }.count
        row.insert(trailer(for: context), at: max(mainPills, 1))
      } else {
        row.append(trailer(for: context))
      }
    }
    row.append(bookmark(for: context))
    if context.showsFollow {
      row.append(follow(for: context))
    }
    if let mark, mark.chrome == .circle {
      row.append(mark)
    }
    if let download = download(for: context) {
      row.append(download)
    }
    // Icon only, always just before More — never a labelled Trailer peer.
    if context.showsShuffle {
      row.append(shuffle(for: context))
    }
    if context.showsMore {
      row.append(more(for: context))
    }
    return row
  }

  /// `[Отслеживать] · Trailer · Replay · bookmark · …`
  private static func awaitingNextEpisodeRow(
    for context: MediaActionContext
  ) -> [MediaActionAppearance] {
    var row: [MediaActionAppearance] = [
      follow(for: context, chrome: .playPill, titled: true)
    ]
    if context.showsTrailer {
      row.append(trailer(for: context))
    }
    row.append(play(for: context, primary: false)) // Replay — the quiet pill beside Follow
    row.append(bookmark(for: context))
    if let download = download(for: context) {
      row.append(download)
    }
    if context.showsMore {
      row.append(more(for: context))
    }
    return row
  }

  /// Play — or, for a title in several versions, a play pill for each of the first
  /// `versionPillLimit`, then «+ ещё N» when there are more than that.
  static func playButtons(for context: MediaActionContext) -> [MediaActionAppearance] {
    guard context.showsVersionButtons else { return [play(for: context)] }
    let shown = min(context.versions.count, context.versionPillLimit)
    var row = (0..<shown).map { version(context.versions[$0], at: $0, for: context) }
    let hidden = context.versions.count - shown
    if hidden > 0 {
      row.append(moreVersions(hidden, for: context))
    }
    return row
  }

  /// «+ ещё 2» — text only, the quiet pill.
  public static func moreVersions(_ count: Int, for context: MediaActionContext) -> MediaActionAppearance {
    let title = MediaActionCopy.moreVersionsTitle(count)
    return MediaActionAppearance(
      id: .moreVersions,
      chrome: .pill,
      systemImage: "",
      title: title,
      accessibilityLabel: title,
      isLoading: context.loading.contains(.moreVersions)
    )
  }

  // MARK: Per-action

  /// One version's play pill. The label is the version's name ("24 fps"), else
  /// «Смотреть» for the first and «Вторая версия» for the second. Its state is that
  /// version's own: a progress bar when started, the Replay glyph and the quieter pill
  /// when watched — the same rules as the single Play button.
  public static func version(_ version: MediaActionVersion,
                             at index: Int,
                             for context: MediaActionContext) -> MediaActionAppearance {
    let id: MediaActionID = switch index {
    case 0: .play
    case 1: .playAlternate
    default: .playThird
    }
    let title = MediaActionCopy.versionTitle(name: version.name, index: index, kind: context.kind)
    switch version.playback {
    case .playAgain:
      return MediaActionAppearance(
        id: id,
        chrome: index == 0 ? .playPill : .pill,
        systemImage: "arrow.clockwise",
        title: title,
        accessibilityLabel: title,
        isLoading: context.loading.contains(id)
      )
    case .resume(let progress, _, _, _):
      return MediaActionAppearance(
        id: id,
        chrome: index == 0 ? .playPill : .pill,
        systemImage: "play.fill",
        title: title,
        progress: progress,
        accessibilityLabel: title,
        isLoading: context.loading.contains(id)
      )
    case .play:
      return MediaActionAppearance(
        id: id,
        chrome: index == 0 ? .playPill : .pill,
        systemImage: "play.fill",
        title: title,
        accessibilityLabel: title,
        isLoading: context.loading.contains(id)
      )
    }
  }

  /// The main Play keeps **one chrome in every state** — the white capsule, Replay
  /// included. Replay used to be the quiet pill, so a title whose state changed while the
  /// page loaded (a stale «Replay E1» becoming «Play E3») got a different control under
  /// the focused one, and focus fell onto the synopsis (Sasha, 2026-11-21). `primary`
  /// false is Replay standing beside a promoted Follow, which is the white one there.
  public static func play(for context: MediaActionContext, primary: Bool = true) -> MediaActionAppearance {
    let loading = context.loading.contains(.play)
    let playback = context.choosesVersion ? versionChooserPlayback(context.playback) : context.playback
    let caption = MediaActionCopy.playCaption(playback: playback, kind: context.kind,
                                              seasonCount: context.seasonCount,
                                              isSeries: context.isSeries)
    switch playback {
    case .playAgain:
      return MediaActionAppearance(
        id: .play,
        chrome: primary ? .playPill : .pill,
        systemImage: replayGlyph,
        title: caption.title,
        accessibilityLabel: caption.accessibility,
        isLoading: loading
      )
    case .play, .resume:
      return MediaActionAppearance(
        id: .play,
        chrome: .playPill,
        systemImage: "play.fill",
        title: caption.title,
        progress: caption.progress,
        accessibilityLabel: caption.accessibility,
        isLoading: loading
      )
    }
  }

  /// A multi-version film's one Play opens the chooser. Resume of the first edition
  /// is that edition's row, not the capsule: the capsule stays the kind title.
  /// Watched stays Play Again.
  private static func versionChooserPlayback(_ playback: PlaybackButtonContent) -> PlaybackButtonContent {
    if case .playAgain = playback { return playback }
    return .play(season: nil, episode: nil)
  }

  /// The phone's Play says only what it does — «Смотреть», «Продолжить» with its bar,
  /// «Пересмотреть» — as the Home banner's did; which episode, and how long is left,
  /// stay in the facts under the title and in VoiceOver's label (Sasha, 2026-11-10).
  /// Anything but the main Play (a version's pill, Follow) is left as it is.
  public static func compactPlay(_ appearance: MediaActionAppearance) -> MediaActionAppearance {
    guard appearance.id == .play, appearance.title != nil else { return appearance }
    // «Где смотреть» already says only what it does.
    guard appearance.systemImage != whereToWatchGlyph,
          appearance.systemImage != openElsewhereGlyph,
          appearance.systemImage != infoGlyph else { return appearance }
    var compact = appearance
    if appearance.progress != nil {
      compact.title = MediaActionCopy.localized("Resume")
    } else if appearance.systemImage == replayGlyph {
      compact.title = MediaActionCopy.localized("Play Again")
    } else {
      compact.title = MediaActionCopy.localized("Play")
    }
    return compact
  }

  /// Play's glyph where there is nothing to play yet (guest Home's hero): «Инфо» opens
  /// the title page.
  public static let infoGlyph = "info.circle"

  /// Play's glyph on a title kino.pub does not have («Где смотреть»).
  public static let whereToWatchGlyph = "play.tv"

  /// Play's glyph on a title not out yet: it opens the title's TMDB page.
  public static let openElsewhereGlyph = "arrow.up.forward"

  /// Play's glyph once everything is watched.
  public static let replayGlyph = "arrow.clockwise"

  public static func markWatched(for context: MediaActionContext) -> MediaActionAppearance {
    let title = MediaActionCopy.localized("Mark as Watched")
    // Two version pills already make the row long; the checkmark stays a circle there.
    let midTitle = context.isMidTitle && !context.showsVersionButtons
    return MediaActionAppearance(
      id: .markWatched,
      chrome: midTitle ? .pill : .circle,
      systemImage: "checkmark",
      title: midTitle ? title : nil,
      accessibilityLabel: title,
      isLoading: context.loading.contains(.markWatched)
    )
  }

  public static func trailer(for context: MediaActionContext) -> MediaActionAppearance {
    let title = MediaActionCopy.localized("Trailer")
    return MediaActionAppearance(
      id: .trailer,
      chrome: .pill,
      systemImage: "play.fill",
      title: title,
      accessibilityLabel: title,
      isLoading: context.loading.contains(.trailer)
    )
  }

  public static func bookmark(for context: MediaActionContext) -> MediaActionAppearance {
    MediaActionAppearance(
      id: .bookmark,
      chrome: .circle,
      systemImage: context.isBookmarked ? "bookmark.fill" : "bookmark",
      accessibilityLabel: MediaActionCopy.localized("Bookmarks"),
      isLoading: context.loading.contains(.bookmark)
    )
  }

  public static func follow(
    for context: MediaActionContext,
    chrome: MediaActionChrome = .circle,
    titled: Bool = false
  ) -> MediaActionAppearance {
    let following = context.isFollowing
    let title = titled ? MediaActionCopy.followTitle(isFollowing: following) : nil
    return MediaActionAppearance(
      id: .follow,
      chrome: chrome,
      systemImage: following
        ? "bell.fill"
        : "bell",
      title: title,
      accessibilityLabel: MediaActionCopy.followTitle(isFollowing: following),
      isLoading: context.loading.contains(.follow)
    )
  }

  public static func download(for context: MediaActionContext) -> MediaActionAppearance? {
    switch context.download {
    case .none, .downloaded:
      return nil
    case .idle:
      return MediaActionAppearance(
        id: .download,
        chrome: .circle,
        systemImage: "arrow.down.to.line",
        accessibilityLabel: MediaActionCopy.localized("Download"),
        isLoading: context.loading.contains(.download)
      )
    case .preparing:
      return MediaActionAppearance(
        id: .download,
        chrome: .circle,
        systemImage: "arrow.down.to.line",
        accessibilityLabel: MediaActionCopy.localized("Download"),
        isLoading: true
      )
    case .downloading(let progress):
      return MediaActionAppearance(
        id: .download,
        chrome: .circle,
        systemImage: "pause.fill",
        circularProgress: progress,
        accessibilityLabel: MediaActionCopy.localized("Pause Download"),
        isLoading: false
      )
    }
  }

  public static func shuffle(for context: MediaActionContext) -> MediaActionAppearance {
    let title = MediaActionCopy.localized("Shuffle")
    return MediaActionAppearance(
      id: .shuffle,
      chrome: .circle,
      systemImage: "shuffle",
      title: nil,
      accessibilityLabel: title,
      isLoading: context.loading.contains(.shuffle)
    )
  }

  public static func more(for context: MediaActionContext) -> MediaActionAppearance {
    MediaActionAppearance(
      id: .more,
      chrome: .circle,
      systemImage: "ellipsis",
      accessibilityLabel: MediaActionCopy.localized("More"),
      isLoading: context.loading.contains(.more)
    )
  }

  /// Everything kino.pub has is watched, the series is not finished, and the next
  /// episode of the season kino.pub is on has a known date — ahead, or already aired and
  /// not uploaded yet. Either way there is nothing to play and something to wait for.
  /// No window on the date: a premiere a month out is still the next thing to follow.
  public static func shouldPromoteFollow(
    isSeries: Bool,
    playback: PlaybackButtonContent,
    seriesFinished: Bool,
    awaitedEpisodeAirDate: Date?
  ) -> Bool {
    guard isSeries, !seriesFinished, case .playAgain = playback else { return false }
    return awaitedEpisodeAirDate != nil
  }
}
