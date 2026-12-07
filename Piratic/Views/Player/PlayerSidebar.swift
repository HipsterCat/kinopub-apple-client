//
//  PlayerSidebar.swift
//  Piratic
//
//  The Mac player's slide-out list on the right (`FeatureFlags.playerSidebar`): the
//  series' episodes by season, a film's versions, and Continue Watching — each row a
//  still with its progress, a title and one line under it, the way Music's Playing Next
//  panel lists a queue (Sasha, 2026-12-02).
//
//  IINA's sidebar behaviour, ideas and numbers only (IINA is GPL, no code copied —
//  `SidebarController`, `SideBarContainer`, iina/iina 2026-06): it slides in over the video from the trailing edge in 0.24 s and fades
//  instead under Reduce Motion; its width is dragged on the inner edge and remembered
//  (IINA's 300…500 range, capped by the window); the window's title bar and Escape close
//  it first; tabs across the top when there is more than one list. By default the list
//  sits beside the picture; IINA's glass over the picture is the View menu variant.
//
//  Live channels show nothing here yet — their programme and channels tabs land on top
//  of the live player's controls (PR #321).
//

#if os(macOS)
import SwiftUI
import Combine
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI
import OSLog

// MARK: - Model

/// What the list shows for the film or episode on screen. Built once per item the window
/// plays, never per tick: progress comes from this device's viewer state as it stood
/// when the item started, as the tvOS Episodes tab reads it (`PlaybackEpisodes`).
@MainActor
@Observable
final class PlayerSidebarModel {

  enum Tab: String, CaseIterable, Identifiable {
    case episodes
    case versions
    case upNext
    case programme
    case channels
    case history

    var id: Self { self }

    var title: LocalizedStringKey {
      switch self {
      case .episodes: "Episodes"
      case .versions: "PlayerSidebar_Versions"
      case .upNext: "Continue Watching"
      case .programme: "TV Guide"
      case .channels: "Channels"
      case .history: "History"
      }
    }
  }

  struct Row: Identifiable {
    let id: Int
    let card: MediaCard
    let title: String
    let meta: String?
    let isNowPlaying: Bool
    /// The synopsis, a few lines of it — the sidebar has the room the rail has not.
    var overview: String? = nil
    /// False for an episode TMDB lists and kino.pub has not uploaded: shown, not played.
    var isPlayable = true
  }

  struct Section: Identifiable {
    let id: Int
    let title: String
    let rows: [Row]
  }

  var tab: Tab = .episodes
  /// The tab asked for before the lists are known (DEBUG `-PIRATICPlayerSidebar <tab>`).
  /// Applied as soon as that tab has rows: set before or after the first `rebuild`,
  /// whichever comes first — `onAppear` and the load task don't promise an order.
  var preferredTab: Tab? {
    didSet { applyPreferredTab() }
  }
  private(set) var seasons: [Section] = []
  private(set) var versions: [Row] = []
  private(set) var upNext: [Row] = []
  private(set) var history: [Row] = []
  private(set) var playingID: Int?
  /// The channel on screen: the list is its programme and the other channels.
  private(set) var liveChannel: TVChannel?
  /// The channels the player can switch to, the one on screen among them.
  private(set) var channels: [TVChannel] = []
  /// What every channel has on, for the Channels tab's second line.
  private(set) var guide: [Int: [EPGProgram]] = [:]
  /// The version row marked as playing — a film opened from its card plays the
  /// `MediaItem`, whose id is not a video's.
  var playingVersionID: Int? { versions.first(where: \.isNowPlaying)?.id }

  private var episodeByID: [Int: Episode] = [:]
  private var variantByID: [Int: PlaybackVariant] = [:]
  private var cardByID: [Int: MediaCard] = [:]
  private var recentByID: [Int: RecentPlaybacks.Entry] = [:]
  private var historyOwnerID: Int?
  private var askedSeriesID: Int?
  /// TMDB's episode for each kino.pub episode (by id), and the ones kino.pub lacks (by
  /// season id) — the title page's alignment (`KinoEpisodeGrid`).
  private var schedules: [Int: EpisodeSchedule] = [:]
  private var holes: [Int: [EpisodeSchedule]] = [:]
  private var scheduledSeriesID: Int?

  var tabs: [Tab] {
    var tabs: [Tab] = []
    // A channel: its programme (manager.liveSchedule, live) and the channels to switch to.
    if liveChannel != nil { tabs += [.programme, .channels] }
    if !seasons.isEmpty { tabs.append(.episodes) }
    if !versions.isEmpty { tabs.append(.versions) }
    if !upNext.isEmpty { tabs.append(.upNext) }
    // History above the list, as Music's (`historyAboveKey`): a section over every other
    // tab, a tab of its own only when there is no other list.
    if !history.isEmpty, !historyAbove || tabs.isEmpty { tabs.append(.history) }
    return tabs
  }

  /// Music's model: History is the section above the list, scrolled out of sight when the
  /// list opens and pulled down into view. Off: History is a tab like the others.
  var historyAbove = false

  var hasContent: Bool { !tabs.isEmpty }

  /// Reads what the item on screen belongs to: the title snapshot the page cached, or —
  /// when it has no seasons yet (Continue Watching from Home, Open Recent) — the title
  /// fetched once, as the tvOS Episodes tab does (`ensureSeriesForEpisodesTab`).
  func load(for manager: PlayerManager) async {
    let item = manager.playItem
    if manager.watchMode == .live, let channel = item as? TVChannel {
      await loadLive(channel)
      return
    }
    guard manager.watchMode == .media else {
      clear()
      return
    }
    let ownerID = item.metadata.id
    let store = AppContext.shared.localProgressStore
    var title = (item as? MediaItem) ?? store.snapshot(for: ownerID)
    rebuild(playing: item, title: title, manager: manager)

    let isEpisode = item is Episode || Self.isDownloadedEpisode(item)
    let needsSeasons = isEpisode && title?.seasons?.isEmpty != false
    let needsTitle = item is PlaybackVariant && title == nil
    if needsSeasons || needsTitle, askedSeriesID != ownerID {
      askedSeriesID = ownerID
      do {
        var fetched = try await manager.contentService.fetchDetails(
          for: String(ownerID), excludeLinks: FeatureFlags.seriesDetailsWithoutLinks).item
        fetched.stampSeasons()
        store.cacheItem(fetched)
        title = fetched
        guard !Task.isCancelled, manager.playItem.id == item.id else { return }
        rebuild(playing: item, title: title, manager: manager)
      } catch {
        // Failed or cancelled: the next load of this title asks again.
        askedSeriesID = nil
        Logger.app.error("Player sidebar: no title \(ownerID) — \(error.localizedDescription, privacy: .public)")
      }
    }

    // Inside the host's task, so closing the player (or the next episode) cancels it.
    guard isEpisode, let series = title, series.seasons?.isEmpty == false,
          await loadSchedules(for: series),
          !Task.isCancelled, manager.playItem.id == item.id else { return }
    rebuild(playing: item, title: series, manager: manager)
  }

  /// A channel's list: the grid's channels (the one on screen first if the grid had none),
  /// History, then what each channel has on from the guide service's cache.
  private func loadLive(_ channel: TVChannel) async {
    clear()
    liveChannel = channel
    var list = TVChannelsModel.playableChannels(playing: channel)
    if !list.contains(where: { $0.id == channel.id }) { list.insert(channel, at: 0) }
    channels = list
    buildHistory(ownerID: -1)
    // A channel opens on its programme: History left over from the film before must not
    // stay selected (it did in one launch of three on the Mac, 2026-12-02).
    if tab != .programme && tab != .channels { tab = .programme }
    applyPreferredTab()
    let schedules = await EPGServiceImpl.shared.schedules(for: list)
    guard !Task.isCancelled, liveChannel?.id == channel.id else { return }
    guide = schedules
    // No guide for this channel (a playlist without XMLTV): the programme tab would only
    // say so; open on the channels to switch to instead.
    if tab == .programme, (schedules[channel.id] ?? []).isEmpty, list.count > 1 { tab = .channels }
  }

  func channel(_ id: Int) -> TVChannel? { channels.first { $0.id == id } }

  /// Names, synopses, air dates and the missing episodes from TMDB's grid, aligned with
  /// kino.pub's seasons as the title page aligns them — once per series.
  /// True when new schedules arrived.
  private func loadSchedules(for series: MediaItem) async -> Bool {
    guard scheduledSeriesID != series.id else { return false }
    let service = AppContext.shared.metadataService
    let identity = MediaIdentity(mediaItem: series)
    let meta = await service.metadata(for: identity)
    let numbers = meta.seasonSummaries.map(\.seasonNumber)
    guard !numbers.isEmpty, !Task.isCancelled else { return false }
    let grid = await service.episodeGrid(for: identity, seasons: numbers)
    guard !grid.isEmpty, !Task.isCancelled else { return false }
    // Marked only once it is in: a load cancelled halfway is asked again next time.
    scheduledSeriesID = series.id
    let kinoSeasons = series.seasons ?? []
    let alignment = KinoEpisodeGrid.alignment(seasons: kinoSeasons, official: grid)
    var schedules: [Int: EpisodeSchedule] = [:]
    var holes: [Int: [EpisodeSchedule]] = [:]
    for season in kinoSeasons {
      for row in alignment.rows(for: season.id) {
        switch row {
        case .matched(let hit):
          if let episode = season.episodes.first(where: { $0.number == hit.kino.number }) {
            schedules[episode.id] = KinoEpisodeGrid.schedule(hit.official)
          }
        case .hole(let official):
          holes[season.id, default: []].append(KinoEpisodeGrid.schedule(official))
        case .extra:
          break
        }
      }
    }
    self.schedules = schedules
    self.holes = holes
    return true
  }

  /// Every pick from the list, and every new item on screen, takes a new number; an
  /// async pick plays only while its number is still the latest.
  private var pickCounter = 0
  func nextPick() -> Int {
    pickCounter += 1
    return pickCounter
  }
  func isLatestPick(_ pick: Int) -> Bool { pick == pickCounter }

  func episode(_ id: Int) -> Episode? { episodeByID[id] }
  func variant(_ id: Int) -> PlaybackVariant? { variantByID[id] }
  func card(_ id: Int) -> MediaCard? { cardByID[id] }
  func recent(_ id: Int) -> RecentPlaybacks.Entry? { recentByID[id] }

  private func applyPreferredTab() {
    guard let preferredTab, tabs.contains(preferredTab) else { return }
    tab = preferredTab
    self.preferredTab = nil
  }

  private func clear() {
    // A channel or trailer took over: a Continue Watching resolve still out must not play.
    pickCounter += 1
    seasons = []
    versions = []
    upNext = []
    history = []
    historyOwnerID = nil
    playingID = nil
    liveChannel = nil
    channels = []
    guide = [:]
  }

  private func rebuild(playing item: any PlayableItem, title: MediaItem?, manager: PlayerManager) {
    let shownID = Self.episode(for: item, in: title).id
    if playingID != shownID { pickCounter += 1 }
    playingID = shownID
    buildSeasons(playing: item, title: title)
    buildVersions(playing: item, title: title)
    buildUpNext(ownerID: item.metadata.id)
    buildHistory(ownerID: item.metadata.id)
    applyPreferredTab()
    if !tabs.contains(tab), let first = tabs.first { tab = first }
  }

  /// A download played from «Загружено» that is an episode (its meta names the season).
  private static func isDownloadedEpisode(_ item: any PlayableItem) -> Bool {
    guard let download = item as? DownloadMeta else { return false }
    return download.metadata.season != nil && download.metadata.video != nil
  }

  /// The series' own episode for a downloaded one, so the list is the series' episodes
  /// as when the episode is played from its page, not Continue Watching. A row played
  /// from here opens the copy on disk again (`PlayerManager.downloadedSource`).
  private static func episode(for item: any PlayableItem, in title: MediaItem?) -> any PlayableItem {
    guard let download = item as? DownloadMeta,
          let season = download.metadata.season, let number = download.metadata.video,
          let match = title?.seasons?.first(where: { $0.number == season })?
            .episodes.first(where: { $0.number == number }) else { return item }
    return match
  }

  private func buildSeasons(playing item: any PlayableItem, title: MediaItem?) {
    guard let list = PlaybackEpisodes(playing: Self.episode(for: item, in: title), series: title) else {
      seasons = []
      episodeByID = [:]
      return
    }
    let viewer = AppContext.shared.viewerState
    episodeByID = list.episodeByID
    seasons = list.seasons.map { group in
      let season = list.seasonByID[group.id]
      var numbered: [(number: Int, row: Row)] = group.episodeIDs.compactMap { id in
        guard let episode = list.episodeByID[id] else { return nil }
        let state = viewer.state(for: .episode(list.seriesID, season: group.number, number: episode.number),
                                 reported: ViewerState(reportedBy: episode))
        return (episode.number,
                Self.row(episode: episode, seriesID: list.seriesID, seasonNumber: group.number,
                         schedule: schedules[id], state: state,
                         isNowPlaying: id == list.playingEpisodeID))
      }
      // TMDB's episodes kino.pub has not uploaded stand in their place, as on the title
      // page: the day they air while ahead, «not on kino.pub» once aired — not playable.
      let onKinoPub = Set(numbered.map(\.number))
      for schedule in holes[group.id] ?? [] where !onKinoPub.contains(schedule.episodeNumber) {
        numbered.append((schedule.episodeNumber, Self.row(missing: schedule, seasonNumber: group.number)))
      }
      let rows = numbered.sorted { $0.number < $1.number }.map(\.row)
      let name = SeasonsRailView.seasonName(season?.title, number: group.displayNumber)
      return Section(id: group.id, title: name, rows: rows)
    }
  }

  /// A film's versions — 24 / 48 fps, a director's cut, the 3D copy — as the title page
  /// lists them (`MediaItem.playbackVariants`, empty unless there are two or more).
  private func buildVersions(playing item: any PlayableItem, title: MediaItem?) {
    let variants = title?.playbackVariants ?? []
    variantByID = Dictionary(variants.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    // A film opened from its card plays the `MediaItem` itself: its first video is on.
    let playingVideoID = (item as? PlaybackVariant)?.id
      ?? ((item is MediaItem) ? variants.first?.id : nil)
    versions = variants.map { variant in
      let duration = variant.duration >= 60 ? variant.duration : nil
      let progress = variant.isWatched ? nil : variant.watchProgress.resumeFraction
      let card = MediaCard(id: variant.id,
                           posterURL: variant.thumbnail,
                           title: variant.title,
                           progress: progress,
                           landscapeImageURL: variant.thumbnail,
                           itemID: variant.mediaId,
                           mediaID: variant.id,
                           isWatched: variant.isWatched,
                           durationSeconds: duration,
                           primaryAction: .play)
      return Row(id: variant.id, card: card, title: variant.title,
                 meta: Self.meta(duration: duration, progress: progress),
                 isNowPlaying: variant.id == playingVideoID)
    }
  }

  /// Home's own Continue Watching (`HomeCatalog.paintedContinueWatchingCards`), minus the
  /// title on screen — the list the tvOS player's Up Next tab draws.
  private func buildUpNext(ownerID: Int) {
    let cards = HomeCatalog.paintedContinueWatchingCards(
      store: AppContext.shared.contentStore,
      localProgressStore: AppContext.shared.localProgressStore)
      .filter { $0.itemID != ownerID && !$0.isWatched }
    cardByID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    upNext = cards.map { card in
      Row(id: card.id, card: card, title: card.title,
          meta: card.overlayLabel.flatMap { $0.isEmpty ? nil : $0 },
          isNowPlaying: false)
    }
  }

  /// Open Recent changed under a loaded list (a new entry, Clear Menu): same rows again.
  /// `@Published` sends before the store changes, so the new entries come in here.
  func refreshHistory(_ entries: [RecentPlaybacks.Entry]) {
    guard let historyOwnerID else { return }
    buildHistory(ownerID: historyOwnerID, from: entries)
    if !tabs.contains(tab), let first = tabs.first { tab = first }
  }

  /// File › Open Recent's list (`RecentPlaybacks`) with pictures; the title on screen is
  /// its first entry and is left out.
  private func buildHistory(ownerID: Int,
                            from all: [RecentPlaybacks.Entry] = RecentPlaybacks.shared.entries) {
    historyOwnerID = ownerID
    let entries = all.filter { $0.titleID != ownerID }
    let store = AppContext.shared.localProgressStore
    recentByID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    history = entries.map { entry in
      let cached = store.snapshot(for: entry.titleID).map(MediaCard.init)
      let still = Self.historyStill(entry, cached: cached)
      let card = MediaCard(id: entry.titleID, posterURL: still, title: entry.title,
                           landscapeImageURL: still, itemID: entry.titleID, primaryAction: .play)
      let detail = entry.detail.flatMap { $0.isEmpty || $0 == entry.title ? nil : $0 }
      return Row(id: entry.titleID, card: card, title: entry.title, meta: detail, isNowPlaying: false)
    }
  }

  /// The picture of a History row: the episode's still, as every episode card draws it,
  /// else the title's wide card from the worker. Only titles with a local resume point
  /// have a snapshot, so the snapshot alone left most rows blank (Sasha 2026-12-07).
  private static func historyStill(_ entry: RecentPlaybacks.Entry, cached: MediaCard?) -> String {
    let images = AppContext.shared.metadataService.images
    if let season = entry.season, let episode = entry.video,
       let url = images.episodeStill(kinopubID: entry.titleID, imdb: nil, season: season, episode: episode,
                                     pixelWidth: 480, kinopubThumb: nil) {
      return url.absoluteString
    }
    if let landscape = cached?.landscapeImageURL, !landscape.isEmpty { return landscape }
    return images.wideCard(kinopubID: entry.titleID, imdb: nil, width: 480)?.absoluteString
      ?? cached?.posterURL ?? ""
  }

  /// The rail's caption rules (`SeasonsRailView.displayTitle` / `dateLabel`): kino.pub's
  /// name else TMDB's, «7. Name»; under it the runtime (or time left) before the date,
  /// «42 мин · 16 ноября 2026»; then the synopsis.
  private static func row(episode: Episode, seriesID: Int, seasonNumber: Int,
                          schedule: EpisodeSchedule?, state: ViewerState,
                          isNowPlaying: Bool) -> Row {
    let name = SeasonsRailView.displayTitle(episode: episode, schedule: schedule)
    let title = EpisodeText(season: nil, number: episode.number, name: name).listItem()
    let duration = episode.duration >= 60 ? episode.duration : nil
    let progress = state.isWatched ? nil : state.resumeFraction
    let still = schedule?.still?.absoluteString ?? episode.thumbnail
    var card = MediaCard(id: episode.id,
                         posterURL: still,
                         title: title,
                         progress: progress,
                         landscapeImageURL: still,
                         itemID: seriesID,
                         video: episode.number,
                         season: seasonNumber,
                         mediaID: episode.id,
                         isWatched: state.isWatched,
                         isSeries: true,
                         durationSeconds: duration,
                         primaryAction: .play)
    if !episode.thumbnail.isEmpty, episode.thumbnail != still {
      card.fallbackLandscapeURL = episode.thumbnail
    }
    // An episode kino.pub has no file for, dated ahead by TMDB, is blocked as on the
    // title page (`SeasonsRailView.clocksOut`).
    let isPlayable = !SeasonsRailView.clocksOut(episode, schedule)
    let date = SeasonsRailView.dateLabel(episode: episode, schedule: schedule,
                                         isSeasonFinale: schedule?.isSeasonFinale == true)
    let meta = [Self.meta(duration: duration, progress: progress), date]
      .compactMap { $0 }.joined(separator: " · ")
    return Row(id: episode.id, card: card, title: title,
               meta: meta.isEmpty ? nil : meta,
               isNowPlaying: isNowPlaying,
               overview: Self.overview(schedule?.overview),
               isPlayable: isPlayable)
  }

  /// An episode only TMDB has: its number and name, the day it airs or that kino.pub
  /// lacks it, its synopsis.
  private static func row(missing schedule: EpisodeSchedule, seasonNumber: Int) -> Row {
    let state = MissingEpisodeAirState(airDate: schedule.airDate)
    // Negative, so it never meets a kino.pub id (`PlaybackEpisodes.announcedID` on tvOS).
    let id = -(seasonNumber * 1_000_000 + schedule.episodeNumber)
    let title = EpisodeText(season: nil, number: schedule.episodeNumber,
                            name: EpisodeTitle.meaningful(schedule.name ?? "")).listItem()
    let card = MediaCard(unavailableEpisodeID: id,
                         number: schedule.episodeNumber,
                         title: schedule.name,
                         episodeLabel: nil,
                         dateLabel: nil,
                         stillURL: schedule.still?.absoluteString,
                         unavailableNotice: state.isAired ? "MediaItem_NotOnKinoPubChip".localized : nil)
    return Row(id: id, card: card, title: title,
               meta: state.caption(withTime: false),
               isNowPlaying: false,
               overview: Self.overview(schedule.overview),
               isPlayable: false)
  }

  private static func overview(_ text: String?) -> String? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return text
  }

  /// «Ещё 12 мин» while part-watched, the runtime otherwise — the same words the
  /// title page's Play says (`MediaActionCopy.remainingLabel`).
  private static func meta(duration: Int?, progress: Double?) -> String? {
    guard let duration else { return nil }
    if let progress, progress > 0 {
      return MediaActionCopy.remainingLabel(progress: progress, durationSeconds: duration)
    }
    return RuntimeText(seconds: duration).formatted(.short)
  }
}

// MARK: - Preferences

/// Open / closed, width and placement outlive the window, as in IINA and Music.
enum PlayerSidebarPreferences {
  static let shownKey = "PlayerSidebar.shown"
  static let widthKey = "PlayerSidebar.width"
  /// Off (default): beside the picture, which narrows to make room, so AVKit's controls
  /// stay whole. On: over the picture on glass, as IINA's — it covers the right end of
  /// AVKit's transport bar, which `AVPlayerView` cannot be told to move (Mac, 2026-12-02).
  static let overlayKey = "PlayerSidebar.overlay"
  /// On: History sits above every list, out of sight until scrolled up to, as Music's
  /// History over Playing Next (Sasha, 2026-12-02: «попробуй как у эпла… свитчем»).
  /// Off (default): a History tab.
  static let historyAboveKey = "PlayerSidebar.historyAbove"
  /// Whether the front player window shows its list now — what Escape closes first.
  @MainActor static var isVisible = false

  /// The live capsule's guide button: the programme in this list, not a second list in a
  /// popover (Sasha, 2026-12-02: «зачем две кнопки очереди»). Toggles: a second press with
  /// the programme out closes the list.
  static let toggleProgrammeNotification = Notification.Name("PlayerSidebar.toggleProgramme")
  @MainActor static func toggleProgramme() {
    NotificationCenter.default.post(name: toggleProgrammeNotification, object: nil)
  }
  static let defaultWidth: Double = 360
  /// IINA's range (`SidebarViewController.widthRange`).
  static let widthRange: ClosedRange<Double> = 300...500
}

/// What the View menu's items act on — the player window in front, when it has a list.
struct PlayerSidebarCommandTarget {
  var isShown: Binding<Bool>
}

struct PlayerSidebarFocusKey: FocusedValueKey {
  typealias Value = PlayerSidebarCommandTarget
}

extension FocusedValues {
  var playerSidebar: PlayerSidebarCommandTarget? {
    get { self[PlayerSidebarFocusKey.self] }
    set { self[PlayerSidebarFocusKey.self] = newValue }
  }
}

/// View › Show Playlist (⌃⌘S, the system's Show Sidebar) and the placement toggle. Present
/// only while a player window with a list is in front.
struct PlayerSidebarCommands: Commands {
  @FocusedValue(\.playerSidebar) private var target: PlayerSidebarCommandTarget?
  @AppStorage(PlayerSidebarPreferences.overlayKey) private var overlay = false
  @AppStorage(PlayerSidebarPreferences.historyAboveKey) private var historyAbove = false

  var body: some Commands {
    CommandGroup(after: .toolbar) {
      if let target {
        Button(target.isShown.wrappedValue ? "PlayerSidebar_Hide" : "PlayerSidebar_Show") {
          target.isShown.wrappedValue.toggle()
        }
        .keyboardShortcut("s", modifiers: [.command, .control])
        Toggle("PlayerSidebar_OverVideo", isOn: $overlay)
        Toggle("PlayerSidebar_HistoryAbove", isOn: $historyAbove)
      }
    }
  }
}

// MARK: - Host

extension View {
  /// The player window's slide-out list, its title bar button and its menu items.
  func playerSidebar(manager: PlayerManager) -> some View {
    modifier(PlayerSidebarHost(manager: manager))
  }
}

private struct PlayerSidebarHost: ViewModifier {
  @ObservedObject var manager: PlayerManager
  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage(PlayerSidebarPreferences.shownKey) private var shown = false
  @AppStorage(PlayerSidebarPreferences.overlayKey) private var overlay = false
  @AppStorage(PlayerSidebarPreferences.historyAboveKey) private var historyAbove = false
  @State private var model = PlayerSidebarModel()

  private var enabled: Bool { FeatureFlags.playerSidebar && model.hasContent }
  private var visible: Bool { enabled && shown }

  /// IINA's 0.24 s slide; a fade under Reduce Motion.
  private var transition: AnyTransition {
    reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity)
  }

  func body(content: Content) -> some View {
    // The window's width, read once here: the docked slot takes exactly the panel's width
    // and the picture the rest (a flexible reader in the slot split the row with it).
    GeometryReader { proxy in
      HStack(spacing: 0) {
        content
          .overlay(alignment: .trailing) {
            if visible && overlay {
              panel(docked: false, container: proxy.size.width)
                .transition(transition)
            }
          }
        if visible && !overlay {
          panel(docked: true, container: proxy.size.width)
            .transition(transition)
        }
      }
    }
    .animation(.easeInOut(duration: 0.24), value: visible)
    .animation(.easeInOut(duration: 0.24), value: overlay)
    // An off flag skips the work, not only the UI: no title fetch, no TMDB grid.
    .task(id: manager.playItem.id) {
      guard FeatureFlags.playerSidebar else { return }
      await model.load(for: manager)
    }
    // Escape asks this, not the stored preference: a channel has no list even while
    // `shown` stays on from the episode before it.
    .onChange(of: visible, initial: true) { _, visible in
      PlayerSidebarPreferences.isVisible = visible
    }
    // A Continue Watching resolve that lands after the window closed must not start playback.
    // Clear Menu must empty History here too, not only in File › Open Recent.
    .onReceive(RecentPlaybacks.shared.$entries.dropFirst()) { model.refreshHistory($0) }
    .onReceive(NotificationCenter.default.publisher(
      for: PlayerSidebarPreferences.toggleProgrammeNotification)) { _ in
      guard model.tabs.contains(.programme) else { return }
      if visible && model.tab == .programme {
        shown = false
      } else {
        model.tab = .programme
        shown = true
      }
    }
    .onDisappear {
      _ = model.nextPick()
      PlayerSidebarPreferences.isVisible = false
    }
    .onChange(of: historyAbove, initial: true) { _, above in
      model.historyAbove = above
      if !model.tabs.contains(model.tab), let first = model.tabs.first { model.tab = first }
    }
    .toolbar {
      // Over a channel the controls' guide button opens the list: one list button.
      if enabled && model.liveChannel == nil {
        ToolbarItem(placement: .primaryAction) {
          Button {
            shown.toggle()
          } label: {
            Label(shown ? "PlayerSidebar_Hide" : "PlayerSidebar_Show", systemImage: "list.bullet")
          }
          .help(shown ? "PlayerSidebar_Hide" : "PlayerSidebar_Show")
        }
      }
    }
    .focusedSceneValue(\.playerSidebar, enabled ? PlayerSidebarCommandTarget(isShown: $shown) : nil)
#if DEBUG
    // `-PIRATICPlayerSidebar episodes|versions|upNext|history`: opens with the list out on
    // that tab, for screenshots with no pointer.
    .onAppear {
      if let raw = UserDefaults.standard.string(forKey: "PIRATICPlayerSidebar") {
        model.preferredTab = PlayerSidebarModel.Tab(rawValue: raw)
        shown = true
      }
    }
#endif
  }

  private func panel(docked: Bool, container: CGFloat) -> some View {
    PlayerSidebarPanel(model: model,
                       isPlaying: manager.isPlaying,
                       liveSchedule: manager.liveSchedule,
                       docked: docked,
                       container: container,
                       onClose: { shown = false },
                       onPlay: play)
  }

  private func play(_ tab: PlayerSidebarModel.Tab, _ id: Int) {
    _ = model.nextPick()
    switch tab {
    case .episodes:
      guard id != model.playingID, let episode = model.episode(id) else { return }
      PlaybackWindowState.shared.show(item: episode, mode: .media, from: navigationState)
    case .versions:
      guard id != model.playingVersionID, let variant = model.variant(id) else { return }
      PlaybackWindowState.shared.show(item: variant, mode: .media, from: navigationState)
    case .programme:
      // A channel's programme shows what is on; nothing in it plays.
      break
    case .channels:
      guard id != model.liveChannel?.id, let channel = model.channel(id) else { return }
      PlaybackWindowState.shared.show(item: channel, mode: .live, from: navigationState)
    case .history:
      guard let entry = model.recent(id) else { return }
      let pick = model.nextPick()
      Task { @MainActor in
        do {
          let playable = try await RecentPlaybacks.shared.resolve(entry)
          // Same rule as Continue Watching: a later pick or a closed player wins.
          guard model.isLatestPick(pick) else { return }
          PlaybackWindowState.shared.show(item: playable, mode: .media, from: navigationState)
        } catch {
          guard model.isLatestPick(pick), !(error is CancellationError) else { return }
          Logger.app.error("Player sidebar: could not open recent \(entry.titleID) — \(error.localizedDescription, privacy: .public)")
          errorHandler.setMessage(error.userFacingMessage)
        }
      }
    case .upNext:
      guard let card = model.card(id) else { return }
      let service = manager.contentService
      let pick = model.nextPick()
      Task { @MainActor in
        do {
          let resolved = try await MediaCardMenuCoordinator.resolve(card, using: service)
          // A later click (or the film moving on) wins over a slow resolve.
          guard model.isLatestPick(pick) else { return }
          PlaybackWindowState.shared.show(item: resolved.playable, mode: .media, from: navigationState)
        } catch {
          guard model.isLatestPick(pick), !(error is CancellationError) else { return }
          Logger.app.error("Player sidebar: could not open \(card.itemID) — \(error.localizedDescription, privacy: .public)")
          errorHandler.setMessage(error.userFacingMessage)
        }
      }
    }
  }
}

// MARK: - Panel

private struct PlayerSidebarPanel: View {
  @Bindable var model: PlayerSidebarModel
  let isPlaying: Bool
  /// The channel's programme as the player keeps it current (`PlayerManager.liveSchedule`).
  let liveSchedule: [EPGProgram]
  let docked: Bool
  /// The window's width, for the 60% cap.
  let container: CGFloat
  let onClose: () -> Void
  let onPlay: (PlayerSidebarModel.Tab, Int) -> Void

  @AppStorage(PlayerSidebarPreferences.widthKey) private var storedWidth = PlayerSidebarPreferences.defaultWidth
  /// The width while the edge is dragged; written to defaults once, on release.
  @State private var dragWidth: Double?
  @State private var dragStartWidth: Double?

  var body: some View {
    content
      .frame(width: clampedWidth(dragWidth ?? storedWidth))
      .overlay(alignment: .leading) { resizeHandle }
  }

  private var content: some View {
    list
      .environment(\.playerSidebarDocked, docked)
      // Docked, the panel runs up beside the title bar, and the scroll view draws its rows
      // up there too (under the edge effect, a smear of stills). The title bar's strip is
      // the panel's black instead.
      .overlay(alignment: .top) {
        if docked {
          Color.black.frame(height: 0).ignoresSafeArea(.container, edges: .top)
        }
      }
      // The tabs are the list's top bar, as the episode Info sheet's are: the rows scroll
      // under them behind the system edge effect.
      .safeAreaBar(edge: .top) {
        // Docked, the bar's own black runs up through the title bar's strip, shown or
        // auto-hidden: the zero-height cover below missed it while the title bar was
        // hidden, and stills scrolled up there as a smear (Mac capture 10, 2026-12-02).
        header.background {
          if docked { Color.black.ignoresSafeArea(edges: .top) }
        }
      }
      .environment(\.colorScheme, .dark)
    .background {
      if docked {
        // The player's own black, with the separator IINA draws when docked: the window
        // colour took the desktop's wallpaper tint (olive) next to the picture.
        Rectangle().fill(Color.black).ignoresSafeArea()
          .overlay(alignment: .leading) {
            // In an HStack so it stands upright: a bare Divider in an overlay is a
            // horizontal hairline across the middle of the list.
            HStack(spacing: 0) { Divider() }.ignoresSafeArea()
          }
      }
    }
    .modifier(FloatingGlass(enabled: !docked))
  }

  /// The episode Info sheet's bar (`InfoPopup.macHeader`): the switch as a large capsule
  /// on interactive glass, the glass xmark at its height on its line.
  private var header: some View {
    HStack(spacing: 8) {
      Group {
        if model.tabs.count > 1 {
          Picker("PlayerSidebar_List", selection: $model.tab) {
            ForEach(model.tabs) { tab in
              Text(tab.title).tag(tab)
            }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .controlSize(.large)
          .piraticGlass(in: .capsule, interactive: true)
        } else if let tab = model.tabs.first {
          Text(tab.title)
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 6)
        }
      }
      .frame(maxWidth: .infinity)
      Button(action: onClose) {
        Label("PlayerSidebar_Hide", systemImage: "xmark")
          .labelStyle(.iconOnly)
          .font(.body.weight(.medium))
          .foregroundStyle(.primary)
          .padding(8)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .piraticGlass(in: Circle(), interactive: true)
      .help("PlayerSidebar_Hide")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
  }

  @ViewBuilder
  private var list: some View {
    switch model.tab {
    case .episodes:
      PlayerSidebarList(sections: model.seasons, history: historyAbove,
                        playingID: model.playingID, isPlaying: isPlaying, onPlay: play)
    case .versions:
      PlayerSidebarList(sections: [.init(id: 0, title: "", rows: model.versions)],
                        history: historyAbove,
                        playingID: model.playingVersionID, isPlaying: isPlaying, onPlay: play)
    case .upNext:
      PlayerSidebarList(sections: [.init(id: 0, title: "", rows: model.upNext)],
                        history: historyAbove,
                        playingID: nil, isPlaying: isPlaying, onPlay: play)
    case .programme:
      if let channel = model.liveChannel {
        PlayerSidebarProgramme(channel: channel, schedule: liveSchedule)
      }
    case .channels:
      if let channel = model.liveChannel {
        PlayerSidebarChannels(channels: model.channels, playing: channel, guide: model.guide,
                              isPlaying: isPlaying) { onPlay(.channels, $0) }
      }
    case .history:
      PlayerSidebarList(sections: [.init(id: 0, title: "", rows: model.history)], history: [],
                        playingID: nil, isPlaying: isPlaying, onPlay: play)
    }
  }

  /// History's rows over the list, when it is not a tab of its own.
  private var historyAbove: [PlayerSidebarModel.Row] {
    model.historyAbove && model.tab != .history ? model.history : []
  }

  /// A History row above the list arrives as `.history`; the rest as the tab's own.
  private func play(_ id: PlayerSidebarList.RowID) {
    switch id {
    case .history(let titleID): onPlay(.history, titleID)
    case .row(let rowID): onPlay(model.tab, rowID)
    // A heading is a scroll anchor only: nothing to play.
    case .header: break
    }
  }

  private func clampedWidth(_ width: Double) -> CGFloat {
    let range = PlayerSidebarPreferences.widthRange
    let upper = max(range.lowerBound, min(range.upperBound, Double(container) * 0.6))
    return CGFloat(min(max(width, range.lowerBound), upper))
  }

  /// IINA's 4 pt strip on the inner edge: drag to widen, the width remembered.
  private var resizeHandle: some View {
    Color.clear
      .frame(width: 6)
      .contentShape(Rectangle())
      .pointerStyle(.frameResize(position: .leading))
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { value in
            let start = dragStartWidth ?? Double(clampedWidth(storedWidth))
            dragStartWidth = start
            dragWidth = start - Double(value.translation.width)
          }
          .onEnded { _ in
            if let dragWidth { storedWidth = Double(clampedWidth(dragWidth)) }
            dragWidth = nil
            dragStartWidth = nil
          }
      )
  }
}

/// IINA's liquid-glass sidebar: inset from the window's edges, rounded, on glass. Over
/// live video, so `piraticPlayerGlass`.
private struct FloatingGlass: ViewModifier {
  let enabled: Bool

  func body(content: Content) -> some View {
    if enabled {
      content
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .piraticPlayerGlass(in: .rect(cornerRadius: 16, style: .continuous))
        .padding(8)
    } else {
      content
    }
  }
}

// MARK: - List

/// One list for every tab: plain rows, no selection. The whole row is the still's Play —
/// hovering it (or the keyboard landing on it) lights the still exactly as hovering the
/// still does, and one click plays (Sasha, 2026-12-02: a List's blue selection read as
/// «chosen» and took three clicks to play). Season headers stay on top while their
/// episodes scroll under them.
private struct PlayerSidebarList: View {
  /// History rows and the tab's rows share one list but come from different id spaces
  /// (a title's id, an episode's id), so their scroll ids are kept apart.
  enum RowID: Hashable {
    case history(Int)
    case row(Int)
    case header(Int)
  }

  let sections: [PlayerSidebarModel.Section]
  /// Music's History above Playing Next: out of sight above the opening row, there when
  /// the list is pulled down. Empty: none.
  let history: [PlayerSidebarModel.Row]
  let playingID: Int?
  let isPlaying: Bool
  let onPlay: (RowID) -> Void

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2, pinnedViews: .sectionHeaders) {
          if !history.isEmpty {
            Section {
              rows(history, id: RowID.history)
            } header: {
              PlayerSidebarHeader(title: String(localized: "History"))
            }
          }
          ForEach(sections) { section in
            if section.title.isEmpty && history.isEmpty {
              rows(section.rows, id: RowID.row)
            } else {
              Section {
                rows(section.rows, id: RowID.row)
              } header: {
                // Under History the tab's own rows need a heading, as Music's «Playing
                // Next» under «History».
                PlayerSidebarHeader(title: section.title.isEmpty
                                    ? String(localized: "PlayerSidebar_UpNextHeader")
                                    : section.title)
                  .id(RowID.header(section.id))
              }
            }
          }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 12)
      }
      .scrollContentBackground(.hidden)
      // Rows going up under the glass tabs fade out behind the system edge effect.
      .scrollEdgeEffectStyle(.hard, for: .top)
      .onAppear { reveal(proxy, animated: false) }
      .onChange(of: playingID) { _, _ in reveal(proxy, animated: true) }
    }
  }

  private func rows(_ rows: [PlayerSidebarModel.Row], id: @escaping (Int) -> RowID) -> some View {
    ForEach(rows) { row in
      PlayerSidebarRow(row: row, isPlaying: isPlaying) { onPlay(id(row.id)) }
        .id(id(row.id))
    }
  }

  /// The row on screen in view when the list opens or the film moves on. With History
  /// above, the list opens at its own first heading so History waits above, out of
  /// sight — unless the playing row is further down, which is then centred (anchoring it
  /// at the top left it under the pinned season heading).
  private func reveal(_ proxy: ScrollViewProxy, animated: Bool) {
    var target: RowID?
    var anchor = UnitPoint.center
    if let playingID { target = .row(playingID) }
    if !history.isEmpty, let first = sections.first {
      let nearTop = playingID.map { id in
        first.rows.prefix(3).contains { $0.id == id }
      } ?? true
      if nearTop {
        target = .header(first.id)
        anchor = .top
      }
    }
    guard let target else { return }
    // After the first layout: a list asked to scroll before it has rows stays at the top.
    Task { @MainActor in
      if animated {
        withAnimation { proxy.scrollTo(target, anchor: anchor) }
      } else {
        proxy.scrollTo(target, anchor: anchor)
      }
    }
  }
}

/// A season's name (or History / Up Next) over its rows, pinned while they scroll.
private struct PlayerSidebarHeader: View {
  let title: String
  @Environment(\.playerSidebarDocked) private var docked

  var body: some View {
    Text(title)
      .font(.headline)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 10)
      .padding(.top, 12)
      .padding(.bottom, 6)
      // Docked: the panel's own black (`.bar` took the wallpaper-tinted window colour,
      // olive). Floating: a material inside the glass — black read as a band there.
      .background {
        if docked { Color.black } else { Rectangle().fill(.thinMaterial) }
      }
      .accessibilityAddTraits(.isHeader)
  }
}

/// One button for the whole row. Hover or keyboard focus = the still's own hover (Play
/// glyph on it) plus the row lit, the same look for both (focus = hover). The row on
/// screen plays nothing again.
private struct PlayerSidebarRow: View {
  let row: PlayerSidebarModel.Row
  let isPlaying: Bool
  let onPlay: () -> Void

  var body: some View {
    Button {
      if row.isPlayable { onPlay() }
    } label: {
      PlayerSidebarRowLabel(row: row, isPlaying: isPlaying)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(row.isNowPlaying ? .isSelected : [])
  }
}

private struct PlayerSidebarRowLabel: View {
  let row: PlayerSidebarModel.Row
  let isPlaying: Bool

  @Environment(\.isFocused) private var isFocused
  @State private var isHovered = false

  private var lit: Bool { (isHovered || isFocused) && !row.isNowPlaying && row.isPlayable }

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      MediaCardView(card: row.card, caption: .none, forcePlayChrome: lit)
        .containerRelativeFrame(.horizontal) { width, _ in width * 0.38 }

      VStack(alignment: .leading, spacing: 2) {
        Text(row.title)
          .font(.body.weight(row.isNowPlaying ? .semibold : .regular))
          .lineLimit(2)
        if let meta = row.meta {
          Text(meta)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .contentTransition(.numericText())
        }
        if let overview = row.overview {
          Text(overview)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .padding(.top, 2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if row.isNowPlaying {
        Image(systemName: "waveform")
          .symbolEffect(.variableColor.iterative, isActive: isPlaying)
          .foregroundStyle(.secondary)
          .accessibilityLabel(Text("PlayerSidebar_NowPlaying"))
      }
    }
    .padding(6)
    .background(.white.opacity(lit ? 0.1 : row.isNowPlaying ? 0.06 : 0),
                in: .rect(cornerRadius: 10, style: .continuous))
    .contentShape(.rect(cornerRadius: 10, style: .continuous))
    .onHover { isHovered = $0 }
  }
}

// MARK: - Live

/// A channel's day, as the guide popover lists it (`LiveGuideList`) but with every
/// programme's picture: the time, the title, the one on air lit with its progress. Opens at
/// what is on.
private struct PlayerSidebarProgramme: View {
  let channel: TVChannel
  let schedule: [EPGProgram]

  var body: some View {
    TimelineView(.everyMinute) { context in
      let now = context.date
      let programmes = schedule
        .filter { Calendar.current.isDateInToday($0.start) || $0.isLive(at: now) }
        .sorted { $0.start < $1.start }
      let onAir = programmes.first { $0.isLive(at: now) }?.start
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(programmes, id: \.start) { program in
              row(program, now: now).id(program.start)
            }
          }
          .padding(.horizontal, 6)
          .padding(.bottom, 12)
        }
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectStyle(.hard, for: .top)
        .overlay {
          if programmes.isEmpty {
            ContentUnavailableView("No programme guide".localized, systemImage: "list.bullet")
          }
        }
        // The guide often arrives after the list: to what is on once it is known.
        .onChange(of: onAir, initial: true) { _, start in
          guard let start else { return }
          Task { @MainActor in proxy.scrollTo(start, anchor: .top) }
        }
      }
    }
  }

  private func row(_ program: EPGProgram, now: Date) -> some View {
    let live = program.isLive(at: now)
    return HStack(alignment: .top, spacing: 12) {
      TVProgrammeArtwork(channel: channel, program: program)
        .overlay(alignment: .bottom) {
          if live { TVProgrammeProgress(program: program, now: now) }
        }
        .containerRelativeFrame(.horizontal) { width, _ in width * 0.38 }
      VStack(alignment: .leading, spacing: 2) {
        if live {
          HStack(spacing: 5) {
            Circle().fill(.red).frame(width: 6, height: 6)
            Text("On Now".localized)
          }
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        Text(program.displayTitle)
          .font(.body.weight(live ? .semibold : .regular))
          .lineLimit(2)
        Text(program.start.formatted(date: .omitted, time: .shortened))
          .font(.subheadline)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .foregroundStyle(program.stop <= now ? .secondary : .primary)
    .padding(6)
    .background(.white.opacity(live ? 0.06 : 0), in: .rect(cornerRadius: 10, style: .continuous))
  }
}

/// The channels to switch to, each with what it has on — the grid's tile picture (the
/// logo on its plate) and the guide's title under the name. One click switches.
private struct PlayerSidebarChannels: View {
  let channels: [TVChannel]
  let playing: TVChannel
  let guide: [Int: [EPGProgram]]
  let isPlaying: Bool
  let onPlay: (Int) -> Void

  var body: some View {
    TimelineView(.everyMinute) { context in
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(channels) { channel in
              PlayerSidebarChannelRow(channel: channel,
                                      program: guide[channel.id]?.live(at: context.date),
                                      isCurrent: channel.id == playing.id,
                                      isPlaying: isPlaying) { onPlay(channel.id) }
                .id(channel.id)
            }
          }
          .padding(.horizontal, 6)
          .padding(.bottom, 12)
        }
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectStyle(.hard, for: .top)
        .onAppear { Task { @MainActor in proxy.scrollTo(playing.id, anchor: .center) } }
      }
    }
  }
}

/// A channel row: the same plain button and hover light as an episode's row.
private struct PlayerSidebarChannelRow: View {
  let channel: TVChannel
  let program: EPGProgram?
  let isCurrent: Bool
  let isPlaying: Bool
  let onPlay: () -> Void

  @Environment(\.isFocused) private var isFocused
  @State private var isHovered = false

  private var lit: Bool { (isHovered || isFocused) && !isCurrent }

  var body: some View {
    Button {
      if !isCurrent { onPlay() }
    } label: {
      HStack(alignment: .top, spacing: 12) {
        TVProgrammeArtwork(channel: channel, program: program)
          .containerRelativeFrame(.horizontal) { width, _ in width * 0.38 }
        VStack(alignment: .leading, spacing: 2) {
          Text(channel.title)
            .font(.body.weight(isCurrent ? .semibold : .regular))
            .lineLimit(1)
          if let program {
            Text(program.displayTitle)
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(2)
              .contentTransition(.opacity)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if isCurrent {
          Image(systemName: "waveform")
            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text("PlayerSidebar_NowPlaying"))
        }
      }
      .padding(6)
      .background(.white.opacity(lit ? 0.1 : isCurrent ? 0.06 : 0),
                  in: .rect(cornerRadius: 10, style: .continuous))
      .contentShape(.rect(cornerRadius: 10, style: .continuous))
      .onHover { isHovered = $0 }
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isCurrent ? .isSelected : [])
  }
}

extension EnvironmentValues {
  /// The sidebar sits beside the picture (black) rather than over it (glass).
  @Entry var playerSidebarDocked = false
}

#endif
