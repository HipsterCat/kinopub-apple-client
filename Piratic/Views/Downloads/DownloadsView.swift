//  The Library's «Загружено»: everything downloaded or downloading, both engines,
//  through `DownloadsCenter`.
//
//  The best of the TV app's and Podcasts' pages (Sasha, 2026-12-03: «мы можем лучше,
//  чем у Эпл ТВ, и лучше, чем в подкастах»): one «⋯» menu holds Hide Watched, Delete All
//  Downloads, the order (download date or release date) and Group by Series. Grouped,
//  the page is a grid of covers — posters or wide covers — each series captioned with
//  its episode count and opening onto its seasons; ungrouped, one list of every episode
//  and film. A download in flight sits in the same list with its ring, not apart.
//  Two tips lead the page: automatic downloads and removing watched ones.
//

import SwiftUI
import Combine
import TipKit
import KinoPubBackend
import PiraticKit
import PiraticUI
import PiraticMedia
import PiraticMetadata

struct DownloadsView: View {

  @Environment(NavigationState.self) var navigationState
  @Environment(\.mediaNavigation) private var mediaNavigation
  @Environment(\.openURL) private var openURL
  /// Hosts Change Images, as on every other card grid.
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
#if os(macOS)
  @Environment(\.openWindow) private var openWindow
#endif
  /// The list redraws when a download starts, finishes or goes — not on progress.
  @ObservedObject private var badge: DownloadsBadge
  private let center: DownloadsCenter

  @AppStorage(DownloadsOptions.groupKey) private var groupsBySeries = true
  @AppStorage(DownloadsOptions.hideWatchedKey) private var hidesWatched = false
  @AppStorage(DownloadsOptions.sortKey) private var sortRaw = DownloadsSort.downloadDate.rawValue
  @AppStorage(DownloadsOptions.descendingKey) private var sortDescending = true
  @AppStorage(DownloadsOptions.coverStyleKey) private var coverStyleRaw = MediaCardRailStyle.posters.rawValue
  /// The row under the pointer (Mac): lit as a list cell, its still's Play on.
  @State private var hoveredRow: String?
  /// Automatic Downloads, watched so the empty page's offer turns into its «on» line.
  @AppStorage(AutoContinueDownloads.enabledKey) private var autoDownloadsOn = false

  /// Watched downloads, worked out when the list changes (it reads saved payloads).
  @State private var watched: Set<String> = []
  @State private var confirmsDeleteAll = false
  /// Bumps when watch marks change, so Hide Watched and the cleanup tip follow them.
  @State private var watchRevision = 0

  /// Pushed onto the Library's stack (`Route.downloads`, iPhone) rather than a place of
  /// its own: no stack of its own then.
  private let embedded: Bool

  init(center: DownloadsCenter = AppContext.shared.downloadsCenter, embedded: Bool = false) {
    self.center = center
    self.embedded = embedded
    self.badge = center.badge
  }

  private var sort: DownloadsSort { DownloadsSort(rawValue: sortRaw) ?? .downloadDate }

  private var entries: [DownloadEntry] {
    let all = DownloadsLibrary.entries(activities: center.activities, downloaded: center.downloaded)
    return DownloadsLibrary.visible(all, hidingWatched: hidesWatched, watched: watched)
  }

  var body: some View {
    if embedded {
      page
    } else {
      RouteStack(tab: .downloads) { page }
    }
  }

  private var page: some View {
    content
      .platformNavigationTitle("Downloaded")
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          DownloadsOptionsMenu(groupsBySeries: $groupsBySeries,
                               hidesWatched: $hidesWatched,
                               sort: sortBinding,
                               sortDescending: $sortDescending,
                               coverStyleRaw: $coverStyleRaw,
                               center: center,
                               hasDownloads: !(center.downloaded.isEmpty && center.activities.isEmpty),
                               onDeleteAll: { confirmsDeleteAll = true })
        }
      }
      .confirmationDialog("Downloads_DeleteAllTitle".localized,
                          isPresented: $confirmsDeleteAll, titleVisibility: .visible) {
        Button("Downloads_DeleteAll".localized, role: .destructive) { center.deleteAll() }
        Button("Cancel".localized, role: .cancel) {}
      } message: {
        Text("Downloads_DeleteAllMessage".localized)
      }
      .mediaCardNewFolderAlert(cardMenu)
      .onAppear {
        center.reloadDownloaded()
        DownloadsCleanup.sweep()
      }
      .task(id: [badge.revision, watchRevision]) {
        watched = DownloadWatched.keys(of: center.downloaded.map(\.meta))
        DownloadsTips.update(center: center, watched: watched)
      }
      // An episode finished in the player (the Mac's is another window, nothing
      // remounts this page). The player writes its resume point every few seconds: the
      // quiet after the last write is one recount, not one per tick.
      .onReceive(NotificationCenter.default.publisher(for: .localWatchProgressDidChange)
        .debounce(for: .seconds(10), scheduler: RunLoop.main)) { _ in
        watchRevision &+= 1
      }
  }

  @ViewBuilder
  private var content: some View {
    let entries = entries
    if center.activities.isEmpty && center.downloaded.isEmpty {
      emptyView
    } else if groupsBySeries {
      grid(entries)
    } else {
      list(entries)
    }
  }

  // MARK: Grouped

  private var coverStyle: MediaCardRailStyle {
    MediaCardRailStyle(rawValue: coverStyleRaw) ?? .posters
  }

  private func grid(_ entries: [DownloadEntry]) -> some View {
    let groups = DownloadsLibrary.groups(entries, by: sort, descending: sortDescending)
    let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
    return MediaCardsListView(
      cards: groups.map(card(for:)),
      onLoadMoreContent: { _ in },
      // A series opens its downloaded seasons; a film its title page.
      navigationLinkProvider: { $0.isSeries ? Route.downloadedSeries($0.itemID) : Route.detailsById($0.itemID) },
      onPlay: { card in
        // A finished copy, not one still on its way (in-flight entries come first).
        if let meta = byID[card.itemID]?.entries.first(where: { $0.downloadedTitle != nil })?.meta {
          play(meta)
        }
      },
      contextMenuProvider: { card in
        guard let group = byID[card.itemID] else { return [] }
        return contextEntries(for: group, card: card)
      },
      // The tips scroll with the grid, as Podcasts' card scrolls with its Library — not
      // a bar pinned over it (Sasha, 2026-12-06).
      header: { inset in
        AnyView(VStack(spacing: 0) {
          DownloadsHeldBackNote(center: center)
            .padding(.horizontal, inset)
          DownloadsTipsBar(horizontalInset: inset)
        })
      })
  }

  /// A series opens its seasons; a film plays (it is on the device), its caption the
  /// year and runtime. «6 серий» sits where a collection's counts do.
  private func card(for group: DownloadGroup) -> MediaCard {
    let first = group.entries.first?.meta
    // The stored file is only the rung for a worker outage: `MediaCard.coverURL` asks the
    // worker's poster route by the title id, the same request as on every other page.
    let poster = group.poster
      ?? AppContext.shared.metadataService.images.url(.poster, kinopubID: group.id, imdb: nil, width: 400)?.absoluteString
      ?? first?.imageUrl ?? ""
    var stats: [MediaCardCaptionStat] = []
    if group.isSeries {
      stats.append(MediaCardCaptionStat(systemImage: group.isDownloading ? "arrow.down.circle.dotted" : "arrow.down.circle",
                                        value: episodeCount(group.entries.count)))
    } else if let first {
      let parts = [first.year.map(String.init), first.durationSeconds.flatMap { RuntimeText(seconds: $0).formatted(.medium) }]
        .compactMap { $0 }
      if !parts.isEmpty {
        // Plain text, like the year line under every other card: no film glyph (Sasha,
        // 2026-12-09, «зачем, когда везде не так»).
        stats.append(MediaCardCaptionStat(systemImage: "", value: parts.joined(separator: " · ")))
      }
    }
    let card = MediaCard(id: group.id,
                         posterURL: poster,
                         title: group.title,
                         itemID: group.id,
                         isSeries: group.isSeries,
                         // A film plays once it is on the device; on its way, its page. As a
                         // poster it opens its page all the same (`opensPlayerOnSelect`).
                         primaryAction: group.isSeries || !group.entries.contains { $0.downloadedTitle != nil }
                           ? .openDetail : .play,
                         captionStats: stats)
    return coverStyle == .wide ? card.asWideTitleCard() : card
  }

  private func contextEntries(for group: DownloadGroup, card: MediaCard) -> [MediaCardContextEntry] {
    var entries: [MediaCardContextEntry] = [
      .action(MediaCardContextAction(id: "open", title: group.isSeries ? "Downloads_OpenSeries".localized
                                                           : "Downloads_OpenTitle".localized,
                                     systemImage: "info.circle", handler: {
        mediaNavigation?(Route.detailsById(group.id))
      }))
    ]
    // The poster opens the title page; the copy on the device plays from here, offline too.
    if !group.isSeries, let meta = group.entries.first(where: { $0.downloadedTitle != nil })?.meta {
      entries.insert(.action(MediaCardContextAction(id: "play", title: "Play".localized,
                                                    systemImage: "play.fill", handler: {
        play(meta)
      })), at: 0)
    }
    entries.append(.action(MediaCardContextAction(id: "delete", title: "Delete Download".localized,
                                                  systemImage: "trash", role: .destructive, handler: {
      remove(group.entries)
    })))
    // The image actions every other card has: Change Images, and in DEBUG the picture URLs.
    if cardMenu.canChangeImages {
      entries.append(.divider(id: "images-divider"))
      entries.append(.action(MediaCardContextAction(id: "change-images", title: String(localized: "Change Images"),
                                                    systemImage: "photo.on.rectangle",
                                                    handler: { cardMenu.changeImages(card) })))
    }
#if DEBUG
    let rows = MediaCardContextMenus.artworkURLRows(for: card, surface: .shelf)
    if !rows.isEmpty {
      entries.append(.divider(id: "image-urls-divider"))
      for (index, row) in rows.enumerated() {
        entries.append(MediaCardContextMenus.imageURLEntry(index: index, role: row.role, url: row.url,
                                                           open: { openURL($0) }))
      }
    }
#endif
    return entries
  }

  // MARK: Flat

  private func list(_ entries: [DownloadEntry]) -> some View {
    let sorted = DownloadsLibrary.sorted(entries, by: sort, descending: sortDescending)
    return List {
      DownloadsHeldBackNote(center: center)
        .padding(.horizontal, 16)
        .listRowInsets(EdgeInsets())
#if !os(tvOS)
        .listRowSeparator(.hidden)
#endif
      DownloadsTipsBar(horizontalInset: 16)
        // The bar has the page margin of its own, as above the grid.
        .listRowInsets(EdgeInsets())
#if !os(tvOS)
        .listRowSeparator(.hidden)
#endif
      ForEach(sorted.indices, id: \.self) { index in
        let entry = sorted[index]
        DownloadEntryRow(entry: entry, center: center, showsSeriesTitle: true,
                         isLit: hoveredRow == entry.id, play: play)
          .modifier(DownloadRowHoverChrome(id: entry.id,
                                           previousID: index > 0 ? sorted[index - 1].id : nil,
                                           nextID: index + 1 < sorted.count ? sorted[index + 1].id : nil,
                                           hovered: $hoveredRow))
      }
    }
    .listStyle(.plain)
  }

  // MARK: Actions

  private var sortBinding: Binding<DownloadsSort> {
    Binding(get: { sort }, set: { sortRaw = $0.rawValue; sortDescending = $0.prefersDescending })
  }

  private func play(_ meta: DownloadMeta) {
    playDownload(meta, navigation: mediaNavigation, navigationState: navigationState) {
#if os(macOS)
      openWindow(id: PlaybackWindowState.windowID)
#endif
    }
  }

  private func remove(_ entries: [DownloadEntry]) {
    for entry in entries {
      if case .active(let id) = entry.state, let activity = center.activities.first(where: { $0.id == id }) {
        center.cancel(activity)
      }
    }
    center.delete(entries.compactMap(\.downloadedTitle))
  }

  /// Downloads is a local-only feature — nothing here can fail to "load", so this
  /// is always an empty state, never an error one. Automatic Downloads is offered in
  /// the empty state itself (its action, as the system empty states carry theirs), not
  /// as a tip above it (Sasha, 2026-12-04); once on, the line says what it does.
  private var emptyView: some View {
    let message = String(format: (autoDownloadsOn ? "Downloads_EmptyAutoOnMessage" : "Downloads_EmptyAutoOffMessage").localized,
                         AutoContinueDownloads.episodesAhead)
    return UnavailableView(title: "You don't have any downloads yet",
                           systemImage: "arrow.down.circle",
                           message: message,
                           retryTitle: autoDownloadsOn ? nil : "Downloads_TurnOnAutomatic",
                           onRetry: autoDownloadsOn ? nil : {
      withAnimation {
        AutoContinueDownloads.isOn = true
        AutomaticDownloadsTip.isOff = false
      }
    })
    .animation(.default, value: autoDownloadsOn)
  }
}

// MARK: - Options menu

/// The page's «⋯»: Hide Watched, Delete All Downloads, the order, Group by Series and,
/// grouped, the cover shape; while something downloads, Pause All and Simultaneous
/// Downloads too (what the Mac's Activity window has).
private struct DownloadsOptionsMenu: View {
  @Binding var groupsBySeries: Bool
  @Binding var hidesWatched: Bool
  @Binding var sort: DownloadsSort
  @Binding var sortDescending: Bool
  @Binding var coverStyleRaw: String
  @ObservedObject var center: DownloadsCenter
  let hasDownloads: Bool
  let onDeleteAll: () -> Void

  var body: some View {
    Menu {
      Section {
        Toggle(isOn: $hidesWatched) {
          Label("Downloads_HideWatched", systemImage: "eye.slash")
        }
        Button(role: .destructive, action: onDeleteAll) {
          Label("Downloads_DeleteAll", systemImage: "trash")
        }
        .systemDestructiveTint()
        .disabled(!hasDownloads)
      }
      // «Сортировка ›» with the order inside: inline, its four rows ran the menu off
      // an iPhone's screen (simulator).
      Menu {
        SortMenuSections(fields: DownloadsSort.allCases,
                         field: $sort,
                         descending: $sortDescending,
                         titleKey: \.titleKey,
                         descendingTitleKey: \.descendingTitleKey,
                         ascendingTitleKey: \.ascendingTitleKey)
      } label: {
        Label("Sort_By", systemImage: "arrow.up.arrow.down")
        Text(LocalizedStringKey(sort.titleKey))
      }
      Section {
        Toggle(isOn: $groupsBySeries) {
          Label("Downloads_GroupBySeries", systemImage: "square.grid.2x2")
        }
        if groupsBySeries {
          Picker(selection: $coverStyleRaw) {
            Label("Downloads_CoversPosters", systemImage: "rectangle.portrait")
              .tag(MediaCardRailStyle.posters.rawValue)
            Label("Downloads_CoversWide", systemImage: "rectangle")
              .tag(MediaCardRailStyle.wide.rawValue)
          } label: {
            Label("Downloads_Covers", systemImage: "rectangle.on.rectangle")
          }
          // A submenu with the shape as its value: inline, the menu ran off an iPhone's
          // screen (simulator).
          .pickerStyle(.menu)
        }
      }
      if center.hasActivity {
        Section {
          if center.isAnyActive {
            Button { center.pauseAll() } label: { Label("Pause Downloads", systemImage: "pause") }
          } else if center.isAnyResumable {
            Button { center.resumeAll() } label: { Label("Resume Downloads", systemImage: "arrow.down") }
          }
          Toggle("Simultaneous Downloads", isOn: $center.simultaneous)
        }
      }
    } label: {
      Label("Download Options", systemImage: "ellipsis")
    }
    .accessibilityIdentifier("piratic.downloads.options")
  }
}

/// Plays a download: the player window on the Mac (`openPlayerWindow` opens it), the
/// player pushed on the stack elsewhere.
@MainActor
func playDownload(_ meta: DownloadMeta, navigation: (@MainActor (any Hashable) -> Void)?,
                  navigationState: NavigationState, openPlayerWindow: () -> Void) {
#if os(macOS)
  PlaybackWindowState.shared.show(item: meta, mode: .media, from: navigationState)
  openPlayerWindow()
#else
  navigation?(DownloadsRoutes.player(meta, token: UUID()))
#endif
}

// MARK: - Series page

/// One series: its downloaded episodes by season, newest season last, as the TV app's
/// show page. The same rows as the flat list, without the series' name on each.
struct DownloadedSeriesPage: View {
  let seriesID: Int
  let center: DownloadsCenter

  @ObservedObject private var badge: DownloadsBadge
  @AppStorage(DownloadsOptions.hideWatchedKey) private var hidesWatched = false
  @State private var watched: Set<String> = []
  /// The row under the pointer (Mac): lit as a list cell, its still's Play on.
  @State private var hoveredRow: String?
  @Environment(\.mediaNavigation) private var mediaNavigation
  @Environment(\.dismiss) private var dismiss
  @Environment(NavigationState.self) private var navigationState
#if os(macOS)
  @Environment(\.openWindow) private var openWindow
#endif

  init(seriesID: Int, center: DownloadsCenter) {
    self.seriesID = seriesID
    self.center = center
    self.badge = center.badge
  }

  private func play(_ meta: DownloadMeta) {
    playDownload(meta, navigation: mediaNavigation, navigationState: navigationState) {
#if os(macOS)
      openWindow(id: PlaybackWindowState.windowID)
#endif
    }
  }

  /// Every download of the series, hidden ones too: what Delete removes and what
  /// leaving the page goes by.
  private var allEntries: [DownloadEntry] {
    DownloadsLibrary.entries(activities: center.activities, downloaded: center.downloaded)
      .filter { $0.meta.id == seriesID }
  }

  private var entries: [DownloadEntry] {
    DownloadsLibrary.visible(allEntries, hidingWatched: hidesWatched, watched: watched)
  }

  private var title: String {
    (center.downloaded.first { $0.meta.id == seriesID }?.meta
      ?? center.activities.first { $0.meta.id == seriesID }?.meta)?.localizedTitle ?? ""
  }

  var body: some View {
    let sections = DownloadsLibrary.seasons(of: entries)
    List {
      ForEach(sections) { section in
        Section {
          let rows = section.entries
          ForEach(rows.indices, id: \.self) { index in
            let entry = rows[index]
            DownloadEntryRow(entry: entry, center: center, showsSeriesTitle: false,
                             isLit: hoveredRow == entry.id, play: play)
              .modifier(DownloadRowHoverChrome(id: entry.id,
                                               previousID: index > 0 ? rows[index - 1].id : nil,
                                               nextID: index + 1 < rows.count ? rows[index + 1].id : nil,
                                               hovered: $hoveredRow))
          }
        } header: {
          if section.season > 0 {
            Text(verbatim: SeasonText(section.season).formatted(.long))
          }
        }
      }
    }
    .listStyle(.plain)
    .navigationTitle(Text(verbatim: title))
#if os(iOS) || os(visionOS)
    // A series' name is often long: inline, it fits (large, it was cut off).
    .navigationBarTitleDisplayMode(.inline)
#endif
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Button {
            mediaNavigation?(Route.detailsById(seriesID))
          } label: {
            Label("Downloads_OpenSeries", systemImage: "info.circle")
          }
          Toggle(isOn: $hidesWatched) {
            Label("Downloads_HideWatched", systemImage: "eye.slash")
          }
          Button(role: .destructive) {
            let entries = allEntries
            for entry in entries {
              if case .active(let id) = entry.state,
                 let activity = center.activities.first(where: { $0.id == id }) {
                center.cancel(activity)
              }
            }
            center.delete(entries.compactMap(\.downloadedTitle))
          } label: {
            Label("Downloads_DeleteSeries", systemImage: "trash")
          }
          .systemDestructiveTint()
        } label: {
          Label("Download Options", systemImage: "ellipsis")
        }
      }
    }
    .task(id: badge.revision) {
      watched = DownloadWatched.keys(of: center.downloaded.filter { $0.meta.id == seriesID }.map(\.meta))
    }
    .onChange(of: allEntries.isEmpty) { _, empty in
      // The last episode went: back to the list rather than an empty page.
      if empty { dismiss() }
    }
  }
}

// MARK: - Row

/// One episode or film, finished or downloading — the flat list and a series' page.
/// Picture, a small line above the name (series and episode, or the year), the name,
/// and under it Play with the runtime; the status and «⋯» trail. A tap plays a finished
/// one and opens the title of one still downloading. Swipe deletes or cancels.
private struct DownloadEntryRow: View {
  let entry: DownloadEntry
  @ObservedObject var center: DownloadsCenter
  let showsSeriesTitle: Bool
  /// The pointer is on the row (Mac): the still is in its hover state — Play and the
  /// runtime on it — wherever on the row the pointer is (Sasha, 2026-12-09).
  var isLit: Bool = false
  let play: (DownloadMeta) -> Void

  @Environment(\.mediaNavigation) private var mediaNavigation
  @ScaledMetric(relativeTo: .body) private var thumbHeight: CGFloat = 62
  @State private var size: Int64?

  private var meta: DownloadMeta { entry.meta }

  private var activity: DownloadActivity? {
    guard case .active(let id) = entry.state else { return nil }
    return center.activities.first { $0.id == id }
  }

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      thumb
      VStack(alignment: .leading, spacing: 3) {
        if let eyebrow {
          Text(eyebrow)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Text(title)
          .font(.body.weight(.semibold))
          .lineLimit(2)
        if let activity {
          DownloadActivityStatus(activity: activity)
        } else {
          footer
        }
      }
      Spacer(minLength: 8)
      if let activity {
        DownloadActivityControl(activity: activity, center: center)
      }
      rowMenu
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
    .onTapGesture { primaryAction() }
#if !os(tvOS)
    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
      if let activity {
        Button(role: .destructive) { center.cancel(activity) } label: {
          Label("Cancel Download", systemImage: "xmark")
        }
        if activity.isActive {
          Button { center.pause(activity) } label: { Label("Pause Download", systemImage: "pause") }
            .tint(.orange)
        }
      } else if let title = entry.downloadedTitle {
        Button(role: .destructive) { center.delete(title) } label: {
          Label("Delete Download", systemImage: "trash")
        }
      }
    }
#endif
    .contextMenu { menuItems }
    .task(id: entry.id) {
      guard let title = entry.downloadedTitle else { return }
      let url = title.localURL
      size = await Task.detached(priority: .utility) { DownloadedTitle.diskSize(at: url) }.value
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }

  private func primaryAction() {
    if entry.downloadedTitle != nil {
      play(meta)
    } else {
      mediaNavigation?(Route.detailsById(meta.id))
    }
  }

  // Words

  /// «Сериал · 2 сезон, 6 серия» in the flat list, «6 серия» on the series' page, the
  /// year for a film.
  private var eyebrow: String? {
    if entry.isEpisode {
      let marker = meta.metadata.video.map {
        // Under a season header the season is said already.
        EpisodeText(season: showsSeriesTitle ? meta.metadata.season : nil, number: $0).formatted(.long)
      } ?? meta.episodeLabel
      return [showsSeriesTitle ? meta.localizedTitle : nil, marker].compactMap { $0 }.joined(separator: " · ")
    }
    return meta.year.map(String.init)
  }

  private var title: String {
    if entry.isEpisode {
      if let name = meta.episodeTitle, !name.isEmpty { return name }
      return meta.originalTitle.isEmpty ? (meta.episodeLabel ?? meta.localizedTitle) : meta.originalTitle
    }
    return meta.localizedTitle
  }

  /// Play with the runtime, then quality and size.
  private var footer: some View {
    HStack(spacing: 8) {
      Button { play(meta) } label: {
        Label {
          Text(verbatim: meta.durationSeconds.flatMap { RuntimeText(seconds: $0).formatted(.medium) }
               ?? String(localized: "Play"))
        } icon: {
          Image(systemName: "play.fill")
        }
        .font(.subheadline.weight(.semibold))
      }
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .controlSize(.small)
      .accessibilityIdentifier("piratic.downloads.play.\(DownloadsLibrary.key(meta))")

      if let detail {
        Text(verbatim: detail)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
  }

  private var detail: String? {
    var parts: [String] = []
    if let quality = meta.quality, !quality.isEmpty { parts.append(quality) }
    if let size, size > 0 { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
    if meta.showsMissingSkipTimings { parts.append("No skip timings".localized) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  // Picture

  private var thumbURL: URL? {
    let images = AppContext.shared.metadataService.images
    if entry.isEpisode, let season = meta.metadata.season, let number = meta.metadata.video {
      return images.episodeStill(kinopubID: meta.id, imdb: nil, season: season, episode: number,
                                 pixelWidth: 360, kinopubThumb: meta.stillUrl ?? meta.imageUrl)
    }
    return downloadPosterURL(meta).flatMap(URL.init(string:))
  }

  /// An episode is the still card every episode list draws (`MediaCardView`): Play and
  /// the runtime under the pointer, the download glyph in its corner. The row's hover
  /// reaches it as the card's own (focus = hover), so the whole row lights the still.
  /// A film keeps its poster, with the same Play on it.
  @ViewBuilder
  private var thumb: some View {
    if entry.isEpisode {
      MediaCardView(card: stillCard, caption: .none)
        .environment(\.keyboardCardFocused, isLit)
        .frame(width: thumbHeight * 16 / 9)
        .accessibilityHidden(true)
    } else {
      ArtworkImage(url: thumbURL) { phase in
        if let image = phase.image {
          image.resizable().aspectRatio(contentMode: .fill)
        } else {
          Color.secondary.opacity(0.15)
        }
      }
      .frame(width: thumbHeight * 2 / 3, height: thumbHeight)
      .overlay {
        if isLit, entry.downloadedTitle != nil {
          LandscapePlayChromeView()
            .transition(.opacity)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay(alignment: .bottomTrailing) {
        if entry.downloadedTitle != nil {
          MediaCardDownloadGlyph(.downloaded).padding(4)
        }
      }
      .animation(.easeOut(duration: 0.15), value: isLit)
      .accessibilityHidden(true)
    }
  }

  private var stillCard: MediaCard {
    let still = thumbURL?.absoluteString ?? ""
    return MediaCard(id: meta.metadata.video ?? meta.id,
                     posterURL: still,
                     title: title,
                     landscapeImageURL: still,
                     itemID: meta.id,
                     video: meta.metadata.video,
                     season: meta.metadata.season,
                     isSeries: true,
                     durationSeconds: meta.durationSeconds,
                     // Plays only once it is on the device: no Play on one on its way.
                     primaryAction: entry.downloadedTitle != nil ? .play : .openDetail)
  }

  // Menu

  private var rowMenu: some View {
    Menu {
      menuItems
    } label: {
      Image(systemName: "ellipsis")
        .font(.body.weight(.semibold))
        .foregroundStyle(.secondary)
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.borderless)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel(Text("More"))
  }

  @ViewBuilder
  private var menuItems: some View {
    if entry.downloadedTitle != nil {
      Button { play(meta) } label: { Label("Play", systemImage: "play") }
    }
    Button {
      mediaNavigation?(Route.detailsById(meta.id))
    } label: {
      Label(entry.isEpisode ? "Downloads_OpenSeries" : "Downloads_OpenTitle", systemImage: "info.circle")
    }
    if let activity {
      Divider()
      DownloadActivityMenuItems(activity: activity, center: center)
    } else if let title = entry.downloadedTitle {
      Divider()
      Button(role: .destructive) { center.delete(title) } label: {
        Label("Delete Download", systemImage: "trash")
      }
      .systemDestructiveTint()
    }
  }
}

/// A download in flight's line: how far, how big, how long left.
private struct DownloadActivityStatus: View {
  let activity: DownloadActivity

  var body: some View {
    Text(verbatim: downloadStatusText(activity, includeDetail: false))
      .font(.caption)
      .foregroundStyle(.secondary)
      .monospacedDigit()
      .lineLimit(1)
  }
}

/// «Загрузки продолжатся после отключения режима энергосбережения»: while the system
/// holds running downloads back (`DownloadsCenter.heldBack`), the reason and that they
/// continue on their own, as Яндекс Музыка says it (Sasha 2026-12-07). Nothing otherwise.
struct DownloadsHeldBackNote: View {
  @ObservedObject var center: DownloadsCenter

  var body: some View {
    if let reason = center.heldBack {
      Text(reason.message)
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .transition(.opacity)
    }
  }
}

// MARK: - Rows

/// Row title: episode marker inside a series section, else the title itself.
private func downloadHeadline(_ meta: DownloadMeta) -> String {
  meta.episodeLabel ?? meta.localizedTitle
}

private func downloadDetail(_ meta: DownloadMeta, includeSeriesTitle: Bool = false) -> String? {
  var parts: [String] = []
  if includeSeriesTitle, meta.episode != nil { parts.append(meta.localizedTitle) }
  if let quality = meta.quality, !quality.isEmpty { parts.append(quality) }
  if meta.showsMissingSkipTimings {
    parts.append("No skip timings".localized)
  }
  return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

/// A download's poster: the worker's route for the title in the cover language, as on every
/// other page; the file stored with the download only without a worker. The stored one is
/// the Kinopoisk one-sheet picked at download time, English for a title that was new then.
func downloadPosterURL(_ meta: DownloadMeta) -> String? {
  CoverArtwork.workerPosterURL(kinopubID: meta.id)
    ?? [meta.posterUrl, meta.imageUrl].compactMap { $0 }.first { !$0.isEmpty }
}

/// Artwork beside a download row, at the row's own type size.
private struct DownloadArtwork: View {
  let url: String
  @ScaledMetric(relativeTo: .body) private var height: CGFloat = 54

  var body: some View {
    ArtworkImage(url: URL(string: url)) { phase in
      if let image = phase.image {
        image.resizable().aspectRatio(contentMode: .fill)
      } else {
        Color.secondary.opacity(0.15)
      }
    }
    .frame(width: height * 2 / 3, height: height)
    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    .accessibilityHidden(true)
  }
}

/// One download in flight: title, what it is and how far, and the ring that pauses it —
/// the TV app's Activity row. Used by the Downloads list and the Mac's Activity window.
struct DownloadActivityRow: View {
  let activity: DownloadActivity
  @ObservedObject var center: DownloadsCenter
  var showsArtwork = false

  var body: some View {
    HStack(spacing: 12) {
      if showsArtwork { DownloadArtwork(url: downloadPosterURL(activity.meta) ?? "") }
      VStack(alignment: .leading, spacing: 2) {
        Text(downloadHeadline(activity.meta))
          .lineLimit(1)
        Text(status)
          .font(.callout)
          .foregroundStyle(.secondary)
          .monospacedDigit()
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      DownloadActivityControl(activity: activity, center: center)
    }
    .accessibilityElement(children: .combine)
  }

  private var status: String { downloadStatusText(activity, includeDetail: true) }
}

/// The ring with pause / continue in it, or Retry for an interrupted download.
struct DownloadActivityControl: View {
  let activity: DownloadActivity
  @ObservedObject var center: DownloadsCenter
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 26

  var body: some View {
    Button {
      if activity.isActive { center.pause(activity) } else { center.resume(activity) }
    } label: {
      ZStack {
        CircularProgressRing(progress: activity.phase == .interrupted ? 0 : activity.progress,
                             lineWidth: 2, color: .accentColor, track: .secondary.opacity(0.3))
        Image(systemName: glyph)
          .font(.system(size: size * 0.38, weight: .bold))
          .foregroundStyle(.secondary)
      }
      .frame(width: size, height: size)
      .contentShape(Circle())
    }
    .buttonStyle(.borderless)
    .accessibilityLabel(Text(LocalizedStringKey(accessibilityTitle)))
    .help(Text(LocalizedStringKey(accessibilityTitle)))
  }

  private var glyph: String {
    switch activity.phase {
    case .downloading, .retrying: "pause.fill"
    case .paused, .queued: "arrow.down"
    case .interrupted: "arrow.clockwise"
    }
  }

  private var accessibilityTitle: String {
    switch activity.phase {
    case .downloading, .retrying: "Pause Download"
    case .paused, .queued: "Resume Download"
    case .interrupted: "Retry Download"
    }
  }
}

/// A row's context menu: the same actions as the ring, plus cancel.
struct DownloadActivityMenuItems: View {
  let activity: DownloadActivity
  @ObservedObject var center: DownloadsCenter

  var body: some View {
    if activity.isActive {
      Button { center.pause(activity) } label: { Label("Pause Download", systemImage: "pause") }
    } else if activity.phase == .interrupted {
      Button { center.retry(activity) } label: { Label("Retry Download", systemImage: "arrow.clockwise") }
    } else {
      Button { center.resume(activity) } label: { Label("Resume Download", systemImage: "arrow.down") }
    }
    Button(role: .destructive) { center.cancel(activity) } label: {
      Label("Cancel Download", systemImage: "xmark")
    }
    .systemDestructiveTint()
  }
}

/// Pause / resume everything and Simultaneous Downloads — the Activity window's footer,
/// as a menu where a page has a toolbar.
struct DownloadsControlsMenu: View {
  @ObservedObject var center: DownloadsCenter

  var body: some View {
    Menu {
      if center.isAnyActive {
        Button { center.pauseAll() } label: { Label("Pause Downloads", systemImage: "pause") }
      } else {
        Button { center.resumeAll() } label: { Label("Resume Downloads", systemImage: "arrow.down") }
      }
      Toggle("Simultaneous Downloads", isOn: $center.simultaneous)
    } label: {
      Label("Download Options", systemImage: "ellipsis")
    }
  }
}


/// A download in flight in words: «Раскопки · 1080p · 42 % · 1,2 ГБ из 3 ГБ · 5 мин осталось».
/// `includeDetail` keeps the series title, episode marker and quality in front.
func downloadStatusText(_ activity: DownloadActivity, includeDetail: Bool) -> String {
    var parts: [String] = []
    // In-flight list is flat — keep the series title next to S/E · quality.
    if includeDetail, let detail = downloadDetail(activity.meta, includeSeriesTitle: true) { parts.append(detail) }
    switch activity.phase {
    case .downloading:
      parts.append(activity.progress.formatted(.percent.precision(.fractionLength(0))))
      if activity.totalBytes > 0 {
        parts.append(String(format: "%@ of %@".localized,
                            ByteCountFormatter.string(fromByteCount: activity.bytesWritten, countStyle: .file),
                            ByteCountFormatter.string(fromByteCount: activity.totalBytes, countStyle: .file)))
      }
      if let remaining = activity.remaining, remaining.isFinite, remaining > 0 {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.allowedUnits = remaining >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.maximumUnitCount = 2
        if let text = formatter.string(from: remaining) {
          parts.append(String(format: "%@ left".localized, text))
        }
      }
    case .paused:
      parts.append(String(format: "Paused · %@".localized,
                          activity.progress.formatted(.percent.precision(.fractionLength(0)))))
    case .queued:
      parts.append("Waiting".localized)
    case .retrying:
      parts.append("Server is busy, retrying soon".localized)
    case .interrupted:
      parts.append("Interrupted".localized)
    }
    return parts.joined(separator: " · ")
  }


/// Mac: the row under the pointer lit as a list cell — the light edge to edge in the row,
/// the separators on both its sides gone (Sasha, 2026-12-09: a separator crossing the lit
/// row read as unfinished). Elsewhere the list as it is.
private struct DownloadRowHoverChrome: ViewModifier {
  let id: String
  let previousID: String?
  let nextID: String?
  @Binding var hovered: String?

  func body(content: Content) -> some View {
#if os(macOS)
    let lit = hovered == id
    content
      .onHover { inside in
        if inside { hovered = id } else if hovered == id { hovered = nil }
      }
      .listRowSeparator(lit || (nextID != nil && hovered == nextID) ? .hidden : .automatic, edges: .bottom)
      .listRowSeparator(lit || (previousID != nil && hovered == previousID) ? .hidden : .automatic, edges: .top)
      .listRowBackground(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(Color.primary.opacity(lit ? 0.08 : 0))
          .padding(.horizontal, 6)
      )
#else
    content
#endif
  }
}
