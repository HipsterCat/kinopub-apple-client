//
//  PlayerSidebar.swift
//  Piratic
//
//  The player's list beside the picture, as Apple Music's Playing Next (Sasha,
//  2026-12-02): it slides in from the right over the video and holds what else this
//  player can show — a series' episodes by season, a channel's programme and the other
//  channels, what was played last. A row is a picture, a title and a line under it; the
//  one on screen wears the now-playing bars; a click plays it.
//
//  Its behaviour on the Mac is IINA's, numbers only (IINA is GPL; nothing copied): a
//  0.24 s slide that turns into a fade with Reduce Motion, a width the viewer drags
//  between 300 and 500 pt (at most 80% of the window) and that is remembered, its own
//  tabs at the top. Toggled by ⌃⌘S (the system's Show Sidebar), the Player menu, the
//  title bar button over a film and the list button in a channel's controls; Esc closes
//  it first.
//

#if os(macOS)
import SwiftUI
import KinoPubBackend
import PiraticKit
import PiraticMedia
import PiraticUI

/// What the sidebar lists. Which of them a player has depends on what it plays.
enum PlayerSidebarTab: String, CaseIterable, Identifiable {
  case episodes, programme, channels, history

  var id: String { rawValue }

  var title: String {
    switch self {
    case .episodes: "Episodes".localized
    case .programme: "Schedule".localized
    case .channels: "Channels".localized
    case .history: "History".localized
    }
  }

  static let storageKey = "playerSidebarTab"
}

/// The player window's sidebar, for the Player menu's toggle.
struct PlayerSidebarShownKey: FocusedValueKey {
  typealias Value = Binding<Bool>
}

extension FocusedValues {
  var playerSidebarShown: Binding<Bool>? {
    get { self[PlayerSidebarShownKey.self] }
    set { self[PlayerSidebarShownKey.self] = newValue }
  }
}

/// IINA's range; the default is Apple Music's queue width.
enum PlayerSidebarMetrics {
  static let widthKey = "playerSidebarWidth"
  static let defaultWidth: Double = 360
  static let widthRange: ClosedRange<Double> = 300...500
  /// IINA's slide.
  static let animation = Animation.easeInOut(duration: 0.24)
  static let thumbnail = CGSize(width: 112, height: 63)
}

struct PlayerSidebar: View {
  @ObservedObject var manager: PlayerManager
  let play: (any PlayableItem, WatchMode) -> Void

  @AppStorage(PlayerSidebarMetrics.widthKey) private var width = PlayerSidebarMetrics.defaultWidth
  @AppStorage(PlayerSidebarTab.storageKey) private var storedTab = ""
  @ObservedObject private var recents = RecentPlaybacks.shared
  /// The series with its seasons, when the snapshot the player opened with had none.
  @State private var fetchedSeries: MediaItem?
  /// What every channel has on, for the Channels tab.
  @State private var guide: [Int: [EPGProgram]] = [:]
  @State private var dragStartWidth: Double?

  private var channel: TVChannel? {
    manager.watchMode == .live ? manager.playItem as? TVChannel : nil
  }

  private var series: MediaItem? {
    let id = manager.playItem.metadata.id
    if let fetchedSeries, fetchedSeries.id == id { return fetchedSeries }
    return AppContext.shared.localProgressStore.snapshot(for: id)
  }

  private var episodes: PlaybackEpisodes? {
    PlaybackEpisodes(playing: manager.playItem, series: series)
  }

  private var tabs: [PlayerSidebarTab] {
    if channel != nil { return [.programme, .channels, .history] }
    if manager.playItem is Episode { return [.episodes, .history] }
    return [.history]
  }

  private var tab: PlayerSidebarTab {
    PlayerSidebarTab(rawValue: storedTab).flatMap { tabs.contains($0) ? $0 : nil } ?? tabs[0]
  }

  var body: some View {
    VStack(spacing: 0) {
      if tabs.count > 1 {
        Picker("", selection: Binding(get: { tab }, set: { storedTab = $0.rawValue })) {
          ForEach(tabs) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
      }
      Divider()
      content
    }
    // Under the window's title bar (its safe area), flush in full screen; the material
    // runs up behind the title bar as Apple Music's.
    .padding(.top, 8)
    .frame(width: width)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(.regularMaterial, ignoresSafeAreaEdges: .all)
    .overlay(alignment: .leading) { resizeHandle }
    .environment(\.colorScheme, .dark)
    .task(id: manager.playItem.metadata.id) { await loadSeriesIfNeeded() }
    .task(id: channel?.id) { await loadGuide() }
  }

  @ViewBuilder
  private var content: some View {
    switch tab {
    case .episodes:
      if let episodes {
        PlayerSidebarEpisodes(list: episodes, play: { play($0, .media) })
      } else {
        placeholder(ProgressView().controlSize(.small))
      }
    case .programme:
      if let channel {
        PlayerSidebarProgramme(channel: channel, schedule: manager.liveSchedule)
      }
    case .channels:
      if let channel {
        PlayerSidebarChannels(playing: channel, guide: guide, play: { play($0, .live) })
      }
    case .history:
      PlayerSidebarHistory(entries: recents.entries, playingTitleID: manager.playItem.metadata.id)
    }
  }

  private func placeholder(_ view: some View) -> some View {
    view.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// The leading edge drags the width, as IINA's; the column cursor on it.
  private var resizeHandle: some View {
    Color.clear
      .frame(width: 6)
      .contentShape(Rectangle())
      .onHover { inside in
        if inside { NSCursor.columnResize.push() } else { NSCursor.pop() }
      }
      .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .onChanged { value in
          let start = dragStartWidth ?? width
          dragStartWidth = start
          let window = NSApp.keyWindow?.frame.width ?? 1200
          let upper = min(PlayerSidebarMetrics.widthRange.upperBound, window * 0.8)
          width = min(max(start - value.translation.width,
                          PlayerSidebarMetrics.widthRange.lowerBound), upper)
        }
        .onEnded { _ in dragStartWidth = nil })
  }

  private func loadSeriesIfNeeded() async {
    guard manager.playItem is Episode, series?.seasons?.isEmpty != false else { return }
    let id = manager.playItem.metadata.id
    guard var item = try? await AppContext.shared.contentService
      .fetchDetails(for: String(id), excludeLinks: FeatureFlags.seriesDetailsWithoutLinks).item
    else { return }
    item.stampSeasons()
    AppContext.shared.localProgressStore.cacheItem(item)
    fetchedSeries = item
  }

  private func loadGuide() async {
    guard let channel else { return }
    var channels = TVChannelsModel.playableChannels()
    if !channels.contains(where: { $0.id == channel.id }) { channels.insert(channel, at: 0) }
    let schedules = await EPGServiceImpl.shared.schedules(for: channels)
    guard !Task.isCancelled else { return }
    guide = schedules
  }
}

// MARK: - Rows

/// One line of the list, as Apple Music's queue: the picture, two lines of text, the row
/// lit under the pointer. The one on screen dims its picture under the now-playing bars.
private struct PlayerSidebarRow<Thumbnail: View>: View {
  let title: String
  var subtitle: String? = nil
  var trailing: String? = nil
  var isCurrent = false
  var isPast = false
  var progress: Double? = nil
  var isWatched = false
  let action: (() -> Void)?
  @ViewBuilder let thumbnail: () -> Thumbnail

  @State var hovering = false

  var body: some View {
    Button {
      action?()
    } label: {
      HStack(spacing: 12) {
        thumbnail()
          .frame(width: PlayerSidebarMetrics.thumbnail.width,
                 height: PlayerSidebarMetrics.thumbnail.height)
          .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
          .overlay(alignment: .bottom) { progressBar }
          .overlay { if isCurrent { nowPlaying } }
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(.body.weight(isCurrent ? .semibold : .regular))
            .lineLimit(2)
          if let subtitle {
            Text(subtitle)
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if isWatched {
          Image(systemName: "checkmark")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityLabel("Watched".localized)
        } else if let trailing {
          Text(trailing)
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .opacity(isPast ? 0.55 : 1)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(.white.opacity(hovering && action != nil ? 0.1 : isCurrent ? 0.06 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    // Not `.disabled`: the row on screen would grey out, and it is the one to read.
    .onHover { hovering = $0 }
    .padding(.horizontal, 6)
    .accessibilityAddTraits(isCurrent ? .isSelected : [])
  }

  @ViewBuilder
  private var progressBar: some View {
    if let progress, progress > 0, !isCurrent {
      GeometryReader { proxy in
        Capsule()
          .fill(.white.opacity(0.3))
          .overlay(alignment: .leading) {
            Capsule().fill(.white).frame(width: proxy.size.width * min(progress, 1))
          }
      }
      .frame(height: 3)
      .padding(5)
    }
  }

  private var nowPlaying: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.black.opacity(0.45))
      Image(systemName: "waveform")
        .font(.title2.weight(.semibold))
        .foregroundStyle(.white)
        .symbolEffect(.variableColor.iterative, options: .repeating)
    }
    .accessibilityLabel("Now Playing".localized)
  }
}

/// A season's name over its episodes, pinned while they scroll, as the section titles of
/// Apple Music's queue.
private struct PlayerSidebarHeader: View {
  let title: String

  var body: some View {
    Text(title)
      .font(.title3.bold())
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 16)
      .padding(.top, 14)
      .padding(.bottom, 6)
      .background(.regularMaterial)
      .accessibilityAddTraits(.isHeader)
  }
}

/// A picture that is still on its way, or none.
private struct PlayerSidebarStill: View {
  let url: URL?

  var body: some View {
    ZStack {
      Color.white.opacity(0.08)
      CachedRemoteImage(url: url, size: PlayerSidebarMetrics.thumbnail, contentMode: .fill)
    }
  }
}

// MARK: - Episodes

private struct PlayerSidebarEpisodes: View {
  let list: PlaybackEpisodes
  let play: (Episode) -> Void

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2, pinnedViews: .sectionHeaders) {
          ForEach(list.seasons, id: \.id) { season in
            Section {
              ForEach(season.episodeIDs, id: \.self) { id in
                if let episode = list.episodeByID[id] {
                  row(episode, season: season).id(id)
                }
              }
            } header: {
              PlayerSidebarHeader(title: list.seasons.count > 1 || season.displayNumber > 1
                                  ? String(format: "MediaItem_SeasonSingle".localized, season.displayNumber)
                                  : "Episodes".localized)
            }
          }
        }
        .padding(.bottom, 12)
      }
      .onAppear { Task { @MainActor in proxy.scrollTo(list.playingEpisodeID, anchor: .center) } }
    }
  }

  private func row(_ episode: Episode, season: PlaybackEpisodes.SeasonGroup) -> some View {
    let state = AppContext.shared.viewerState.state(
      for: .episode(list.seriesID, season: season.number, number: episode.number),
      reported: ViewerState(reportedBy: episode))
    let current = episode.id == list.playingEpisodeID
    let name = EpisodeTitle.meaningful(episode.title)
    return PlayerSidebarRow(
      title: EpisodeText(season: nil, number: episode.number, name: name).listItem(),
      subtitle: episode.duration >= 60 ? Self.minutes(episode.duration) : nil,
      isCurrent: current,
      progress: state.resumeFraction,
      isWatched: state.isWatched && !current,
      action: current ? nil : { play(episode) }
    ) {
      PlayerSidebarStill(url: URL(string: episode.thumbnail))
    }
  }

  private static func minutes(_ seconds: Int) -> String {
    Swift.Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
  }
}

// MARK: - Live

/// Today's programmes from the guide (and the one on air, if it started yesterday).
private func sidebarProgrammes(_ schedule: [EPGProgram], now: Date) -> [EPGProgram] {
  schedule
    .filter { Calendar.current.isDateInToday($0.start) || $0.isLive(at: now) }
    .sorted { $0.start < $1.start }
}

private struct PlayerSidebarProgramme: View {
  let channel: TVChannel
  let schedule: [EPGProgram]

  var body: some View {
    TimelineView(.everyMinute) { context in
      let now = context.date
      let programmes = sidebarProgrammes(schedule, now: now)
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(programmes, id: \.start) { program in
              let live = program.isLive(at: now)
              PlayerSidebarRow(
                title: program.displayTitle,
                subtitle: live ? "On Now".localized : nil,
                trailing: program.start.formatted(date: .omitted, time: .shortened),
                isPast: program.stop <= now,
                // Nothing to play: a channel shows what is on air.
                action: nil
              ) {
                TVProgrammeArtwork(channel: channel, program: program)
                  .overlay(alignment: .bottom) {
                    if live { TVProgrammeProgress(program: program, now: now) }
                  }
              }
              .id(program.start)
            }
          }
          .padding(.vertical, 8)
        }
        .overlay {
          if programmes.isEmpty {
            ContentUnavailableView("No programme guide".localized, systemImage: "list.bullet")
          }
        }
        // To what is on air once the guide knows it (it often arrives after the list).
        .onChange(of: programmes.first(where: { $0.isLive(at: now) })?.start, initial: true) { _, live in
          guard let live else { return }
          Task { @MainActor in proxy.scrollTo(live, anchor: .top) }
        }
      }
    }
  }
}

private struct PlayerSidebarChannels: View {
  let playing: TVChannel
  let guide: [Int: [EPGProgram]]
  let play: (TVChannel) -> Void

  var body: some View {
    TimelineView(.everyMinute) { context in
      let channels = Self.channels(with: playing)
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(channels) { channel in
              let current = channel.id == playing.id
              PlayerSidebarRow(
                title: channel.title,
                subtitle: guide[channel.id]?.live(at: context.date)?.displayTitle,
                isCurrent: current,
                action: current ? nil : { play(channel) }
              ) {
                TVProgrammeArtwork(channel: channel, program: nil)
              }
              .id(channel.id)
            }
          }
          .padding(.vertical, 8)
        }
        .onAppear { Task { @MainActor in proxy.scrollTo(playing.id, anchor: .center) } }
      }
    }
  }

  private static func channels(with playing: TVChannel) -> [TVChannel] {
    var channels = TVChannelsModel.playableChannels()
    if !channels.contains(where: { $0.id == playing.id }) { channels.insert(playing, at: 0) }
    return channels
  }
}

// MARK: - History

/// File › Open Recent's list, with pictures: a click plays it again from where it was left.
private struct PlayerSidebarHistory: View {
  let entries: [RecentPlaybacks.Entry]
  let playingTitleID: Int

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 2) {
        ForEach(entries) { entry in
          let current = entry.titleID == playingTitleID
          PlayerSidebarRow(
            title: entry.title,
            subtitle: entry.detail == entry.title ? nil : entry.detail,
            isCurrent: current,
            action: current ? nil : { RecentPlaybacks.shared.open(entry) }
          ) {
            PlayerSidebarStill(url: Self.still(for: entry.titleID))
          }
        }
      }
      .padding(.vertical, 8)
    }
    .overlay {
      if entries.isEmpty {
        ContentUnavailableView("Nothing played yet".localized, systemImage: "clock")
      }
    }
  }

  private static func still(for titleID: Int) -> URL? {
    guard let item = AppContext.shared.localProgressStore.snapshot(for: titleID) else { return nil }
    let card = MediaCard(item)
    return URL(string: card.landscapeImageURL ?? card.posterURL)
  }
}
#endif
