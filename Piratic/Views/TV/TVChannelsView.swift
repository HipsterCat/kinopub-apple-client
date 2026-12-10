//
//  TVChannelsView.swift
//  Piratic
//

#if os(tvOS)
import SwiftUI
import UIKit
import PiraticUI
import KinoPubBackend

/// The TV tab: kino.pub's live channels as a grid of their logos, each named under its
/// tile. Select plays the channel's stream in the app's one player, in live mode
/// (`Route.livePlayer`).
///
/// A channel is a drawn tile in the 16:9 still cell — the same section every genre grid
/// is — with its logo letterboxed onto it (`TVPageTile.logoURL`), and under its name what
/// is on air now (`EPGService`). Rows by schedule are a later stage (Asana › TV).
struct TVChannelsView: View {
  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @EnvironmentObject private var authState: AuthState
  @StateObject private var model: TVChannelsModel
  /// The viewer's own sources (playlists added on another device arrive through the
  /// iCloud Keychain); adding one on the TV itself is a later step.
  @State private var sources = TVSourceStore.shared
  @AppStorage(TVChannelSort.storageKey) private var sort = TVChannelSort.standard
  /// Read when the page appears and when the order changes: a play from this page is
  /// counted once the player opens, and the grid must not reshuffle under the viewer.
  @State private var history = TVChannelHistory.ledger()

  init(model: @autoclosure @escaping () -> TVChannelsModel) {
    _model = StateObject(wrappedValue: model())
  }

  private var hasKinoPub: Bool { authState.userState == .authorized }

  var body: some View {
    RouteStack(tab: .tv) {
      // Once a minute, so a programme that ended gives way to the next under its channel.
      TimelineView(.everyMinute) { timeline in
        page(at: timeline.date)
      }
      // Under the tab bar, as every tab's page is (`MainView.page`).
      .ignoresSafeArea()
      // `load` reuses a fresh `/v1/tv` answer (≤1 h); Retry still calls `fetch`.
      .task(id: hasKinoPub) { if hasKinoPub { await model.load() } }
      .task { await sources.refresh() }
    }
  }

  private func page(at date: Date) -> some View {
    TVPage(
      sections: sections(at: date),
      status: status,
      accessibilityID: "piratic.page.tv",
      onSelect: { _, item in
        guard case .tile(let tile) = item, let id = Int(tile.id) else { return }
        if let channel = model.channel(id: id), hasKinoPub, !channel.stream.isEmpty {
          navigationState.push(.livePlayer(channel, token: UUID()))
          return
        }
        guard let channel = ownChannel(id: id) else { return }
        Task {
          do {
            let playable = try await sources.playable(channel)
            navigationState.push(.livePlayer(playable, token: UUID()))
          } catch {
            errorHandler.setError(error)
          }
        }
      },
      onRetry: { Task { await model.fetch() } },
      // Stable across the minute TimelineView tick (EPG subtitles change; the list does not),
      // so focus memory survives the player pop.
      contentID: contentID
    )
  }

  private var contentID: String {
    let kinoPub = hasKinoPub ? model.channels.map { String($0.id) } : []
    let own = sources.sources.flatMap { sources.channels[$0.id] ?? [] }.map { String($0.id) }
    return (kinoPub + own).joined(separator: ",")
  }

  private func ownChannel(id: Int) -> TVChannel? {
    guard id < 0 else { return nil }
    for source in sources.sources {
      if let found = sources.channels[source.id]?.first(where: { $0.id == id }) { return found }
    }
    return nil
  }

  /// Each own source as a titled grid under kino.pub's.
  private func ownSections(at date: Date) -> [TVPageSection] {
    sources.sources.compactMap { source -> TVPageSection? in
      let list = sources.channels[source.id] ?? []
      guard !list.isEmpty else { return nil }
      return .tiles(id: "source-\(source.id.uuidString)", title: source.name, columns: Self.columns, flow: .grid,
                    tiles: list.map { channel in
                      Self.tile(for: channel, onAir: sources.schedules[channel.id]?.live(at: date))
                    })
    }
  }

  /// Five across — the HIG's 320 pt still, which is the logos' own 240×180 at 1080p.
  static let columns = 5

  private func sections(at date: Date) -> [TVPageSection] {
    let own = ownSections(at: date)
    guard hasKinoPub else { return own }
    let title: String? = own.isEmpty ? nil : "Collection_SourceName".localized
    if model.channels.isEmpty && model.isLoading {
      // The same cells the baked list paints, so a cold load is not a shorter grid.
      return [.placeholder(id: "channels", title: title, kind: .still, columns: Self.columns,
                           flow: .grid, count: TVChannelCatalog.channels.count)] + own
    }
    guard !model.channels.isEmpty else { return own }
    return [.tiles(id: "channels", title: title, columns: Self.columns, flow: .grid,
                   tiles: model.channels.map { channel in
                     Self.tile(for: channel, onAir: model.nowPlaying(channelID: channel.id, at: date))
                   })] + own
  }

  /// The logo's plate, or the quiet grey a channel outside the baked list gets.
  private static func plate(for id: Int) -> UIColor {
    guard let hex = TVChannelCatalog.plateHex(for: id) else {
      return UIColor(white: 0.16, alpha: 1)
    }
    return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                   green: CGFloat((hex >> 8) & 0xFF) / 255,
                   blue: CGFloat(hex & 0xFF) / 255,
                   alpha: 1)
  }

  /// The line under the tile is what's on air (falling back to the channel name),
  /// focused and at rest — no channel-name swap. Long programmes marquee while
  /// focused (`TVMediaItemContentConfiguration` / system focus marquee).
  static func tile(for channel: TVChannel, onAir: EPGProgram? = nil) -> TVPageTile {
    let program = onAir?.displayTitle
    return TVPageTile(id: String(channel.id),
                      title: program ?? channel.title,
                      tint: Self.plate(for: channel.id),
                      style: .flat,
                      logo: Self.logo(for: channel),
                      liveBadge: onAir?.isLiveBroadcast == true ? String(localized: "LIVE") : nil)
  }

  /// Bundled asset when the catalog has one; otherwise the CDN / payload URL.
  static func logo(for channel: TVChannel) -> TVPageLogo? {
    switch TVChannelCatalog.bundledLogo(for: channel.id) {
    case .full(let name):
      return .bundled(name)
    case .mark(let logo, let focusBackground):
      return .bundledMark(logo: logo, focusBackground: focusBackground)
    case nil:
      return channel.logo.flatMap(URL.init(string:)).map { .remote($0) }
    }
  }

  private var status: TVPageStatus {
    if !hasKinoPub {
      guard sources.hasSources else {
        return .unavailable(title: "TVSource_Empty_Title", systemImage: "antenna.radiowaves.left.and.right",
                            message: "TVSource_Empty_MessageTV".localized)
      }
      return .content
    }
    if !sources.hasSources, model.channels.isEmpty, let error = model.loadError {
      return .failed(message: error.userFacingMessage, retryTitle: "Try Again".localized)
    }
    if model.channels.isEmpty && !model.isLoading && !sources.hasSources {
      return .message("No channels on air right now".localized)
    }
    return .content
  }
}
#else
import SwiftUI
import PiraticUI
import KinoPubBackend

/// Mac and iPad: the TV page — kino.pub's live channels while kino.pub is connected, then
/// each of the viewer's own sources (an IPTV playlist, a Plex or Jellyfin server's Live
/// TV) as its own section, added from «+» in the bar (Sasha, 2026-12-04). A grid of logos,
/// what is on air under each, a click plays the channel live (`Route.livePlayer`). Same
/// model and logos as the tvOS grid; the cells are plain SwiftUI, sized by the window (an
/// adaptive column of a preferred width, not a column count).
struct TVChannelsView: View {
  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @EnvironmentObject private var authState: AuthState
  @StateObject private var model: TVChannelsModel
  @State private var sources = TVSourceStore.shared
  @AppStorage(TVChannelSort.storageKey) private var sort = TVChannelSort.standard
  /// Read when the page appears and when the order changes: a play from this page is
  /// counted once the player opens, and the grid must not reshuffle under the viewer.
  @State private var history = TVChannelHistory.ledger()
  /// The programme whose «О передаче» is open, from a tile's menu.
  @State private var info: ProgrammeInfo?
  /// The kind of source whose add sheet is open.
  @State private var adding: TVSource.Kind?
  /// A source the viewer asked to remove, waiting for the confirmation.
  @State private var removing: TVSource?
  /// A Plex / Jellyfin channel being tuned before the player opens.
  @State private var tuning: Int?

  private struct ProgrammeInfo: Identifiable {
    let channel: TVChannel
    let program: EPGProgram
    let play: (() -> Void)?
    var id: String { "\(channel.id)-\(program.start.timeIntervalSince1970)" }
  }

  init(model: @autoclosure @escaping () -> TVChannelsModel) {
    _model = StateObject(wrappedValue: model())
  }

  private var hasKinoPub: Bool { authState.userState == .authorized }

  /// Nothing connected: the page is its empty state.
  private var isEmptyPage: Bool { !hasKinoPub && !sources.hasSources }

  var body: some View {
    RouteStack(tab: .tv) {
      ScrollView {
        TimelineView(.everyMinute) { timeline in
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 20, alignment: .top)],
                    alignment: .leading, spacing: 24) {
            if hasKinoPub {
              Section {
                ForEach(sort.sorted(model.channels, history: history)) { channel in
                  channelCell(channel, at: timeline.date)
                }
              } header: {
                if sources.hasSources {
                  sectionHeader(title: "Collection_SourceName".localized, error: model.channels.contains { !$0.stream.isEmpty }
                                ? nil : model.loadError?.userFacingMessage)
                }
              }
            }
            ForEach(sources.sources) { source in
              sourceSections(source, at: timeline.date)
            }
          }
          .scenePadding()
        }
      }
      .overlay { statusView }
      .sheet(item: $info) { info in
        TVProgrammeInfoSheet(channel: info.channel, program: info.program, play: info.play)
      }
      .sheet(item: $adding) { kind in
        TVSourceSheet(kind: kind)
      }
      .confirmationDialog(String(format: "TVSource_Remove_Title".localized, removing?.name ?? ""),
                          isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                          titleVisibility: .visible) {
        Button("TVSource_Remove".localized, role: .destructive) {
          if let removing { sources.remove(removing.id) }
          removing = nil
        }
      }
      .platformNavigationTitle("TV".localized)
      .toolbar {
        // Page buttons left of the shared gear: the order, then add right beside the gear.
        // Add is there on the empty page too (Sasha 2026-12-06), next to the centre button,
        // and keeps its place when the sort button appears with the first channels.
        if !isEmptyPage {
          ToolbarItem(placement: .primaryAction) {
            Menu {
              Picker("Sort_By".localized, selection: $sort) {
                ForEach(TVChannelSort.allCases) { Text($0.title).tag($0) }
              }
              .pickerStyle(.inline)
            } label: {
              Label("Sort_By".localized, systemImage: "arrow.up.arrow.down")
            }
            .help(Text("Sort_By"))
          }
        }
        ToolbarItem(placement: .primaryAction) {
          addMenu {
            Label("TVSource_AddMenu".localized, systemImage: "plus")
          }
          .help(Text("TVSource_AddMenu"))
        }
      }
      .onAppear { history = TVChannelHistory.ledger() }
      .onChange(of: sort) { history = TVChannelHistory.ledger() }
      .task(id: hasKinoPub) {
        if hasKinoPub { await model.load() }
      }
      .task {
        await sources.refresh()
#if DEBUG
        // `-PIRATICPlayOwnChannel <n>`: the n-th channel of the first own source, live —
        // for checking playback without clicking through the page.
        if let index = Int(UserDefaults.standard.string(forKey: "PIRATICPlayOwnChannel") ?? "") {
          // A playlist added by `-PIRATICAddPlaylist` in this launch is still loading.
          for _ in 0..<60 {
            if let source = sources.sources.first, let list = sources.channels[source.id], !list.isEmpty {
              if list.indices.contains(index), let play = playAction(for: list[index]) { play() }
              break
            }
            try? await Task.sleep(for: .milliseconds(500))
          }
        }
#endif
      }
    }
  }

  /// The «+» menu: one row per kind of source.
  private func addMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
    Menu {
      ForEach(TVSource.Kind.allCases) { kind in
        Button {
          adding = kind
        } label: {
          SwiftUI.Label(String(format: "TVSource_AddKind".localized, kind.title), systemImage: kind.systemImage)
        }
      }
    } label: {
      label()
    }
  }

  /// A source's section; a playlist with groups gets one section per group under its name.
  @ViewBuilder
  private func sourceSections(_ source: TVSource, at date: Date) -> some View {
    let list = sort.sorted(sources.channels[source.id] ?? [], history: history)
    let groups = Self.groups(list, origin: sources.origin(of:))
    if groups.count > 1 {
      Section {
      } header: {
        sourceHeader(source, isEmpty: list.isEmpty)
      }
      ForEach(groups, id: \.name) { group in
        Section {
          ForEach(group.channels) { channelCell($0, at: date) }
        } header: {
          Text(group.name)
            .font(TypeScale.cardMeta.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    } else {
      Section {
        ForEach(list) { channelCell($0, at: date) }
      } header: {
        sourceHeader(source, isEmpty: list.isEmpty)
      }
    }
  }

  private struct ChannelGroup {
    let name: String
    let channels: [TVChannel]
  }

  /// `group-title`s in the playlist's own order; channels without one go under the first.
  private static func groups(_ channels: [TVChannel], origin: (TVChannel) -> TVSourceChannel?) -> [ChannelGroup] {
    var order: [String] = []
    var byName: [String: [TVChannel]] = [:]
    for channel in channels {
      let name = origin(channel)?.group ?? ""
      if byName[name] == nil { order.append(name) }
      byName[name, default: []].append(channel)
    }
    guard order.count > 1 else { return [] }
    return order.map { ChannelGroup(name: $0.isEmpty ? "TVSource_Group_Other".localized : $0, channels: byName[$0] ?? []) }
  }

  private func sourceHeader(_ source: TVSource, isEmpty: Bool) -> some View {
    let error = sources.errors[source.id]
    return HStack(alignment: .firstTextBaseline, spacing: 8) {
      sectionHeader(title: source.name, error: isEmpty ? error : nil)
      if sources.loading.contains(source.id) {
        ProgressView().controlSize(.small)
      }
      Menu {
        Button {
          Task { await sources.load(source, force: true) }
        } label: {
          Label("TVSource_Refresh".localized, systemImage: "arrow.clockwise")
        }
        Button(role: .destructive) {
          removing = source
        } label: {
          Label("TVSource_Remove".localized, systemImage: "trash")
        }
        .systemDestructiveTint()
      } label: {
        Label("TVSource_SourceMenu".localized, systemImage: "ellipsis.circle")
          .labelStyle(.iconOnly)
      }
      .menuIndicator(.hidden)
      .fixedSize()
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
    }
  }

  private func sectionHeader(title: String, error: String?) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: title)
        .font(TypeScale.rowHeader)
        .foregroundStyle(.secondary)
      if let error {
        Text(error)
          .font(TypeScale.cardMeta)
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func onAir(_ channel: TVChannel, at date: Date) -> EPGProgram? {
    TVSourceStore.isOwn(channel) ? sources.schedules[channel.id]?.live(at: date)
      : model.nowPlaying(channelID: channel.id, at: date)
  }

  private func upcoming(_ channel: TVChannel, after date: Date) -> [EPGProgram] {
    guard TVSourceStore.isOwn(channel) else { return model.upcoming(channelID: channel.id, after: date) }
    return Array((sources.schedules[channel.id] ?? []).filter { $0.start > date }.prefix(3))
  }

  /// Plays `channel`: a Plex / Jellyfin channel is tuned first (its stream is the server's
  /// answer to that one play).
  private func playAction(for channel: TVChannel) -> (() -> Void)? {
    if !channel.stream.isEmpty {
      return { navigationState.push(.livePlayer(channel, token: UUID())) }
    }
    guard TVSourceStore.isOwn(channel) else { return nil }
    return {
      guard tuning == nil else { return }
      tuning = channel.id
      Task {
        defer { tuning = nil }
        do {
          let playable = try await sources.playable(channel)
          navigationState.push(.livePlayer(playable, token: UUID()))
        } catch {
          errorHandler.setError(error)
        }
      }
    }
  }

  private func channelCell(_ channel: TVChannel, at date: Date) -> some View {
    let play = playAction(for: channel)
    let program = onAir(channel, at: date)
    return Button {
      play?()
    } label: {
      ChannelTile(channel: channel, onAir: program, now: date, playable: play != nil)
        .overlay {
          if tuning == channel.id {
            ProgressView().controlSize(.regular).tint(.white)
          }
        }
    }
    .railCardInnerControl()
    .buttonStyle(MediaCardButtonStyle())
    .disabled(play == nil)
    // One keyboard stop per channel; its focus wears the hover look.
    .keyboardFocusCard(channel.id, action: play)
    // Right click on the Mac, touch and hold on iPhone/iPad, as the episode
    // cards have (Sasha, 2026-12-02): play, and what comes on next.
    .contextMenu {
      if let play {
        Button(action: play) { Label("Play".localized, systemImage: "play.fill") }
      }
      // What the guide says the programme is, as the system player's Info shows a
      // film's (Sasha, 2026-12-02).
      if let program {
        Button {
          info = ProgrammeInfo(channel: channel, program: program, play: play)
        } label: {
          Label("About the Programme".localized, systemImage: "info.circle")
        }
      }
      let next = upcoming(channel, after: date)
      if !next.isEmpty {
        Section("Up Next".localized) {
          ForEach(next, id: \.start) { program in
            Text(verbatim: program.start.formatted(date: .omitted, time: .shortened)
                 + "  " + program.displayTitle)
          }
        }
      }
    }
  }

  @ViewBuilder
  private var statusView: some View {
    if isEmptyPage {
      // Nothing connected yet: what this page is for, and the way to fill it.
      ContentUnavailableView {
        Label("TVSource_Empty_Title".localized, systemImage: "antenna.radiowaves.left.and.right")
      } description: {
        Text("TVSource_Empty_Message")
      } actions: {
        // The empty pages' glass capsule («Продолжить» on an empty «Загружено»,
        // `UnavailableView`), Sasha 2026-12-04.
#if os(macOS)
        // A Mac `Menu` ignores `.buttonStyle(.glass)` and stays a grey pop-up slab
        // (Sasha 2026-12-05: «кнопка не стеклянная»): the glass surface itself under a
        // borderless menu, as the Mac filter chips do (LibraryFiltersBar).
        addMenu {
          Text("TVSource_AddMenu")
            .padding(.horizontal, 6)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .controlSize(.large)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(.capsule)
        .piraticGlass(in: .capsule, interactive: true)
        .fixedSize()
#else
        addMenu {
          Text("TVSource_AddMenu")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .fixedSize()
#endif
      }
    } else if hasKinoPub && !sources.hasSources {
      kinoPubStatus
    }
  }

  @ViewBuilder
  private var kinoPubStatus: some View {
    if let error = model.loadError, !model.channels.contains(where: { !$0.stream.isEmpty }) {
      ContentUnavailableView {
        Label("TV".localized, systemImage: "antenna.radiowaves.left.and.right")
      } description: {
        Text(error.userFacingMessage)
      } actions: {
        Button("Try Again".localized) { Task { await model.fetch() } }
      }
      .background(.background)
    } else if model.channels.isEmpty {
      if model.isLoading {
        ProgressView()
      } else {
        ContentUnavailableView("No channels on air right now".localized,
                               systemImage: "antenna.radiowaves.left.and.right")
      }
    }
  }
}

/// One channel: its logo on its plate at 16:9, the programme on air (or the name) under it.
///
/// The caption always takes two lines, so the grid does not jump when the guide arrives:
/// the programme fades in over the channel's name, which then moves to the second line —
/// held empty until then (Sasha, 2026-12-02). Hover and keyboard focus wear the horizontal
/// cards' look: the plate dims and the glass Play comes up (focus = hover).
private struct ChannelTile: View {
  let channel: TVChannel
  let onAir: EPGProgram?
  /// The minute the grid was drawn for: how far into the programme it is.
  let now: Date
  let playable: Bool

  @Environment(\.keyboardCardFocused) private var keyboardCardFocused
  @State private var isHovered = false

  private var isEngaged: Bool { playable && (isHovered || keyboardCardFocused) }

  /// The episode cards' corner (`MediaCardView.artworkShape`).
  private static let shape = RoundedRectangle(cornerRadius: Metrics.cardCornerRadius, style: .continuous)

  var body: some View {
    VStack(spacing: 6) {
      artwork
      // The episode card's caption (Continue Watching, History): centred, its title and
      // the line under it in the same type (Sasha, 2026-12-02).
      VStack(spacing: 4) {
        Text(onAir?.displayTitle ?? channel.title)
          .font(TypeScale.episodeCardTitle)
          .lineLimit(1)
          .contentTransition(.opacity)
          .help(onAir?.displayTitle ?? channel.title)
        Text(channel.title)
          .font(TypeScale.cardMeta)
          .foregroundStyle(Color.Piratic.subtitle)
          .lineLimit(1)
          .opacity(onAir == nil ? 0 : 1)
          .accessibilityHidden(onAir == nil)
      }
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
    }
    .animation(.easeInOut(duration: 0.3), value: onAir?.title)
    .contentShape(Rectangle())
    // Hover = click: the caption plays too, so the pointer over it lights the picture
    // as well (Sasha, 2026-12-02) — the whole card is one hover target.
    .onHover { isHovered = $0 }
    .accessibilityElement(children: .combine)
  }

  private var artwork: some View {
    Self.shape
      .fill(plate)
      .aspectRatio(16 / 9, contentMode: .fit)
      .overlay { picture }
      .overlay(alignment: .topLeading) {
        if onAir?.isLiveBroadcast == true {
          TVLiveBadge().padding(8).transition(.opacity)
        }
      }
      .overlay {
        // The horizontal cards' pointer affordance (`MediaCardView.artworkBox`).
        Color.black.opacity(isEngaged ? 0.1 : 0)
          .allowsHitTesting(false)
      }
#if os(macOS)
      .overlay(alignment: .bottomLeading) {
        // Hover / focus: how far the programme is, as «Продолжить» shows how far a film is
        // — the bar along the bottom and «Ещё 14 мин» (Sasha, 2026-12-02).
        if isEngaged, let elapsed {
          ZStack(alignment: .bottomLeading) {
            ProgressBar(fraction: elapsed.fraction)
              .frame(maxHeight: .infinity, alignment: .bottom)
            LandscapeTimeBadge(durationSeconds: elapsed.duration, progress: elapsed.fraction,
                               isWatched: false)
              .padding(6)
          }
          .transition(.opacity)
          .allowsHitTesting(false)
        }
      }
      .overlay {
        if isEngaged {
          LandscapePlayChromeView(glyph: .play)
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
            .allowsHitTesting(false)
        }
      }
#endif
      .clipShape(Self.shape)
      // The episode cards' hairline rim, so a white picture keeps its edge on a white
      // page (Sasha, 2026-12-02).
      .piraticGlassRim(in: Self.shape)
      .animation(.easeOut(duration: 0.15), value: isEngaged)
  }

  /// The programme's length and how much of it has gone, when the guide knows it.
  private var elapsed: (duration: Int, fraction: Double)? {
    guard let onAir else { return nil }
    let length = onAir.stop.timeIntervalSince(onAir.start)
    guard length >= 60 else { return nil }
    let fraction = now.timeIntervalSince(onAir.start) / length
    guard fraction > 0, fraction < 1 else { return nil }
    return (Int(length), fraction)
  }

  /// The programme's own picture when the guide has one (Yandex TV), over the logo, which
  /// stays while it loads and if it fails (Sasha, 2026-12-02).
  @ViewBuilder
  private var picture: some View {
    if let url = onAir?.image(alias: "960x540") {
      CachedRemoteImage(url: url, contentMode: .fill) { logo } failure: { logo }
    } else {
      logo
    }
  }

  private var logo: some View { TVChannelLogoPlate.logo(for: channel) }

  private var plate: Color { TVChannelLogoPlate.plate(for: channel) }
}
/// The progress line along a still's bottom edge, drawn as the horizontal cards draw it
/// (`MediaCardView.progressBar`): white on a translucent track, over the picture.
private struct ProgressBar: View {
  let fraction: Double

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.white.opacity(0.35))
        Capsule()
          .fill(Color.white)
          .frame(width: geometry.size.width * min(max(fraction, 0), 1))
      }
    }
    .frame(height: 3)
    .padding(.horizontal, 1)
  }
}

#endif
