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
    case history

    var id: Self { self }

    var title: LocalizedStringKey {
      switch self {
      case .episodes: "Episodes"
      case .versions: "PlayerSidebar_Versions"
      case .upNext: "Continue Watching"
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

  private var episodeByID: [Int: Episode] = [:]
  private var variantByID: [Int: PlaybackVariant] = [:]
  private var cardByID: [Int: MediaCard] = [:]
  private var recentByID: [Int: RecentPlaybacks.Entry] = [:]
  private var askedSeriesID: Int?

  var tabs: [Tab] {
    var tabs: [Tab] = []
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
    guard manager.watchMode == .media else {
      clear()
      return
    }
    let ownerID = item.metadata.id
    let store = AppContext.shared.localProgressStore
    var title = (item as? MediaItem) ?? store.snapshot(for: ownerID)
    rebuild(playing: item, title: title, manager: manager)

    let needsSeasons = item is Episode && title?.seasons?.isEmpty != false
    let needsTitle = item is PlaybackVariant && title == nil
    guard needsSeasons || needsTitle, askedSeriesID != ownerID else { return }
    askedSeriesID = ownerID
    do {
      var fetched = try await manager.contentService.fetchDetails(
        for: String(ownerID), excludeLinks: FeatureFlags.seriesDetailsWithoutLinks).item
      fetched.stampSeasons()
      store.cacheItem(fetched)
      title = fetched
      guard manager.playItem.id == item.id else { return }
      rebuild(playing: item, title: title, manager: manager)
    } catch {
      Logger.app.error("Player sidebar: no title \(ownerID) — \(error.localizedDescription, privacy: .public)")
    }
  }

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
    seasons = []
    versions = []
    upNext = []
    history = []
    playingID = nil
  }

  private func rebuild(playing item: any PlayableItem, title: MediaItem?, manager: PlayerManager) {
    playingID = item.id
    buildSeasons(playing: item, title: title)
    buildVersions(playing: item, title: title)
    buildUpNext(ownerID: item.metadata.id)
    buildHistory(ownerID: item.metadata.id)
    applyPreferredTab()
    if !tabs.contains(tab), let first = tabs.first { tab = first }
  }

  private func buildSeasons(playing item: any PlayableItem, title: MediaItem?) {
    guard let list = PlaybackEpisodes(playing: item, series: title) else {
      seasons = []
      episodeByID = [:]
      return
    }
    let viewer = AppContext.shared.viewerState
    episodeByID = list.episodeByID
    seasons = list.seasons.map { group in
      let season = list.seasonByID[group.id]
      let rows = group.episodeIDs.compactMap { id -> Row? in
        guard let episode = list.episodeByID[id] else { return nil }
        let state = viewer.state(for: .episode(list.seriesID, season: group.number, number: episode.number),
                                 reported: ViewerState(reportedBy: episode))
        return Self.row(episode: episode, seriesID: list.seriesID, seasonNumber: group.number,
                        state: state, isNowPlaying: id == list.playingEpisodeID)
      }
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

  /// File › Open Recent's list (`RecentPlaybacks`) with pictures; the title on screen is
  /// its first entry and is left out.
  private func buildHistory(ownerID: Int) {
    let entries = RecentPlaybacks.shared.entries.filter { $0.titleID != ownerID }
    let store = AppContext.shared.localProgressStore
    recentByID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    history = entries.map { entry in
      let cached = store.snapshot(for: entry.titleID).map(MediaCard.init)
      let still = cached?.landscapeImageURL ?? cached?.posterURL ?? ""
      let card = MediaCard(id: entry.titleID, posterURL: still, title: entry.title,
                           landscapeImageURL: still, itemID: entry.titleID, primaryAction: .play)
      let detail = entry.detail.flatMap { $0.isEmpty || $0 == entry.title ? nil : $0 }
      return Row(id: entry.titleID, card: card, title: entry.title, meta: detail, isNowPlaying: false)
    }
  }

  private static func row(episode: Episode, seriesID: Int, seasonNumber: Int,
                          state: ViewerState, isNowPlaying: Bool) -> Row {
    let name = EpisodeTitle.meaningful(episode.title)
    let title = EpisodeText(season: nil, number: episode.number, name: name).listItem()
    let duration = episode.duration >= 60 ? episode.duration : nil
    let progress = state.isWatched ? nil : state.resumeFraction
    let card = MediaCard(id: episode.id,
                         posterURL: episode.thumbnail,
                         title: title,
                         progress: progress,
                         landscapeImageURL: episode.thumbnail,
                         itemID: seriesID,
                         video: episode.number,
                         season: seasonNumber,
                         mediaID: episode.id,
                         isWatched: state.isWatched,
                         isSeries: true,
                         durationSeconds: duration,
                         primaryAction: .play)
    return Row(id: episode.id, card: card, title: title,
               meta: Self.meta(duration: duration, progress: progress),
               isNowPlaying: isNowPlaying)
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
    HStack(spacing: 0) {
      content
        .overlay(alignment: .trailing) {
          if visible && overlay {
            panel(docked: false)
              .transition(transition)
          }
        }
      if visible && !overlay {
        panel(docked: true)
          .transition(transition)
      }
    }
    .animation(.easeInOut(duration: 0.24), value: visible)
    .animation(.easeInOut(duration: 0.24), value: overlay)
    .task(id: manager.playItem.id) { await model.load(for: manager) }
    .onChange(of: historyAbove, initial: true) { _, above in
      model.historyAbove = above
      if !model.tabs.contains(model.tab), let first = model.tabs.first { model.tab = first }
    }
    .toolbar {
      if enabled {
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

  private func panel(docked: Bool) -> some View {
    PlayerSidebarPanel(model: model,
                       isPlaying: manager.isPlaying,
                       docked: docked,
                       onClose: { shown = false },
                       onPlay: play)
  }

  private func play(_ tab: PlayerSidebarModel.Tab, _ id: Int) {
    guard id != model.playingID || tab == .upNext || tab == .history else { return }
    switch tab {
    case .episodes:
      guard let episode = model.episode(id) else { return }
      PlaybackWindowState.shared.show(item: episode, mode: .media, from: navigationState)
    case .versions:
      guard let variant = model.variant(id) else { return }
      PlaybackWindowState.shared.show(item: variant, mode: .media, from: navigationState)
    case .history:
      guard let entry = model.recent(id) else { return }
      RecentPlaybacks.shared.open(entry)
    case .upNext:
      guard let card = model.card(id) else { return }
      let service = manager.contentService
      Task { @MainActor in
        do {
          let resolved = try await MediaCardMenuCoordinator.resolve(card, using: service)
          PlaybackWindowState.shared.show(item: resolved.playable, mode: .media, from: navigationState)
        } catch {
          Logger.app.error("Player sidebar: could not open \(card.itemID) — \(error.localizedDescription, privacy: .public)")
        }
      }
    }
  }
}

// MARK: - Panel

private struct PlayerSidebarPanel: View {
  @Bindable var model: PlayerSidebarModel
  let isPlaying: Bool
  let docked: Bool
  let onClose: () -> Void
  let onPlay: (PlayerSidebarModel.Tab, Int) -> Void

  @AppStorage(PlayerSidebarPreferences.widthKey) private var storedWidth = PlayerSidebarPreferences.defaultWidth
  @State private var dragStartWidth: Double?

  var body: some View {
    GeometryReader { proxy in
      let width = clampedWidth(in: proxy.size.width)
      HStack(spacing: 0) {
        Spacer(minLength: 0)
        content
          .frame(width: width)
          .overlay(alignment: .leading) { resizeHandle(container: proxy.size.width) }
      }
    }
  }

  private var content: some View {
    list
      // The tabs are the list's top bar, as the episode Info sheet's are: the rows scroll
      // under them behind the system edge effect.
      .safeAreaBar(edge: .top) { header }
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
                        playingID: model.playingID, isPlaying: isPlaying, onPlay: play)
    case .upNext:
      PlayerSidebarList(sections: [.init(id: 0, title: "", rows: model.upNext)],
                        history: historyAbove,
                        playingID: nil, isPlaying: isPlaying, onPlay: play)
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
    }
  }

  private func clampedWidth(in container: CGFloat) -> CGFloat {
    let range = PlayerSidebarPreferences.widthRange
    let upper = max(range.lowerBound, min(range.upperBound, Double(container) * 0.6))
    return CGFloat(min(max(storedWidth, range.lowerBound), upper))
  }

  /// IINA's 4 pt strip on the inner edge: drag to widen, the width remembered.
  private func resizeHandle(container: CGFloat) -> some View {
    Color.clear
      .frame(width: 6)
      .contentShape(Rectangle())
      .pointerStyle(.frameResize(position: .leading))
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { value in
            let start = dragStartWidth ?? Double(clampedWidth(in: container))
            dragStartWidth = start
            storedWidth = start - Double(value.translation.width)
          }
          .onEnded { _ in
            storedWidth = Double(clampedWidth(in: container))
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

/// One native list for every tab: arrows move, Return or a double-click plays, the
/// still plays on a single click (its hover Play glyph says so), season headers stay on
/// top while their episodes scroll under them.
private struct PlayerSidebarList: View {
  /// History rows and the tab's rows live in one list but come from different id spaces
  /// (a title's id, an episode's id), so the selection keeps them apart.
  enum RowID: Hashable {
    case history(Int)
    case row(Int)
  }

  let sections: [PlayerSidebarModel.Section]
  /// Music's History above Playing Next: out of sight above the opening row, there when
  /// the list is pulled down. Empty: none.
  let history: [PlayerSidebarModel.Row]
  let playingID: Int?
  let isPlaying: Bool
  let onPlay: (RowID) -> Void

  @State private var selection: RowID?

  var body: some View {
    ScrollViewReader { proxy in
      List(selection: $selection) {
        if !history.isEmpty {
          Section("History") {
            rows(history, id: RowID.history)
          }
        }
        ForEach(sections) { section in
          if section.title.isEmpty {
            if history.isEmpty {
              rows(section.rows, id: RowID.row)
            } else {
              // Under History the tab's own rows need a heading of their own, as Music's
              // «Playing Next» under «History».
              Section("PlayerSidebar_UpNextHeader") {
                rows(section.rows, id: RowID.row)
              }
            }
          } else {
            Section(section.title) {
              rows(section.rows, id: RowID.row)
            }
          }
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .contextMenu(forSelectionType: RowID.self) { ids in
        if let id = ids.first {
          Button("Play") { onPlay(id) }
        }
      } primaryAction: { ids in
        if let id = ids.first { onPlay(id) }
      }
      .onAppear { reveal(proxy, animated: false) }
      .onChange(of: playingID) { _, _ in reveal(proxy, animated: true) }
    }
  }

  private func rows(_ rows: [PlayerSidebarModel.Row], id: @escaping (Int) -> RowID) -> some View {
    ForEach(rows) { row in
      PlayerSidebarRow(row: row, isPlaying: isPlaying) { onPlay(id(row.id)) }
        .tag(id(row.id))
        .id(id(row.id))
        .listRowBackground(Color.clear)
    }
  }

  /// The row on screen, in view and selected, when the list opens or the film moves on.
  /// With History above and nothing playing in this list, the list's first row goes to the
  /// top so History waits above it, out of sight.
  private func reveal(_ proxy: ScrollViewProxy, animated: Bool) {
    let target: RowID
    let anchor: UnitPoint
    if let playingID {
      target = .row(playingID)
      anchor = history.isEmpty ? .center : .top
      selection = target
    } else if !history.isEmpty, let first = sections.first?.rows.first {
      target = .row(first.id)
      anchor = .top
    } else {
      return
    }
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

private struct PlayerSidebarRow: View {
  let row: PlayerSidebarModel.Row
  let isPlaying: Bool
  let onPlay: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Button(action: onPlay) {
        MediaCardView(card: row.card, caption: .none)
      }
      .buttonStyle(.plain)
      .containerRelativeFrame(.horizontal) { width, _ in width * 0.38 }

      VStack(alignment: .leading, spacing: 2) {
        Text(row.title)
          .font(.body)
          .lineLimit(2)
        if let meta = row.meta {
          Text(meta)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .contentTransition(.numericText())
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if row.isNowPlaying {
        Image(systemName: "waveform")
          .symbolEffect(.variableColor.iterative, isActive: isPlaying)
          .foregroundStyle(.tint)
          .accessibilityLabel(Text("PlayerSidebar_NowPlaying"))
      }
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
  }
}

#endif
