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
  @StateObject private var model: TVChannelsModel
  @AppStorage(TVChannelSort.storageKey) private var sort = TVChannelSort.standard
  /// Read when the page appears and when the order changes: a play from this page is
  /// counted once the player opens, and the grid must not reshuffle under the viewer.
  @State private var history = TVChannelHistory.ledger()

  init(model: @autoclosure @escaping () -> TVChannelsModel) {
    _model = StateObject(wrappedValue: model())
  }

  var body: some View {
    RouteStack(tab: .tv) {
      // Once a minute, so a programme that ended gives way to the next under its channel.
      TimelineView(.everyMinute) { timeline in
        page(at: timeline.date)
      }
      // Under the tab bar, as every tab's page is (`MainView.page`).
      .ignoresSafeArea()
      // `load` reuses a fresh `/v1/tv` answer (≤1 h); Retry still calls `fetch`.
      .task { await model.load() }
    }
  }

  private func page(at date: Date) -> some View {
    TVPage(
      sections: sections(at: date),
      status: status,
      accessibilityID: "piratic.page.tv",
      onSelect: { _, item in
        guard case .tile(let tile) = item,
              let id = Int(tile.id),
              let channel = model.channel(id: id),
              !channel.stream.isEmpty else { return }
        navigationState.push(.livePlayer(channel, token: UUID()))
      },
      onRetry: { Task { await model.fetch() } },
      // Stable across the minute TimelineView tick (EPG subtitles change; the list does not),
      // so focus memory survives the player pop.
      contentID: model.channels.map { String($0.id) }.joined(separator: ",")
    )
  }

  /// Five across — the HIG's 320 pt still, which is the logos' own 240×180 at 1080p.
  static let columns = 5

  private func sections(at date: Date) -> [TVPageSection] {
    if model.channels.isEmpty && model.isLoading {
      // The same cells the baked list paints, so a cold load is not a shorter grid.
      return [.placeholder(id: "channels", title: nil, kind: .still, columns: Self.columns,
                           flow: .grid, count: TVChannelCatalog.channels.count)]
    }
    guard !model.channels.isEmpty else { return [] }
    return [.tiles(id: "channels", title: nil, columns: Self.columns, flow: .grid,
                   tiles: model.channels.map { channel in
                     Self.tile(for: channel, onAir: model.nowPlaying(channelID: channel.id, at: date))
                   })]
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
    if model.channels.isEmpty, let error = model.loadError {
      return .failed(message: error.userFacingMessage, retryTitle: "Try Again".localized)
    }
    if model.channels.isEmpty && !model.isLoading {
      return .message("No channels on air right now".localized)
    }
    return .content
  }
}
#else
import SwiftUI
import PiraticUI
import KinoPubBackend

/// Mac and iPad: kino.pub's live channels as a grid of their logos, what is on air under
/// each, a click plays the channel live (`Route.livePlayer`) — the TV tab's page, in the
/// sidebar's «Каталог» once ticked in Edit (Sasha, 2026-11-30). Same model and logos as
/// the tvOS grid; the cells are plain SwiftUI, sized by the window (an adaptive column of
/// a preferred width, not a column count).
struct TVChannelsView: View {
  @Environment(NavigationState.self) private var navigationState
  @StateObject private var model: TVChannelsModel
  @AppStorage(TVChannelSort.storageKey) private var sort = TVChannelSort.standard
  /// Read when the page appears and when the order changes: a play from this page is
  /// counted once the player opens, and the grid must not reshuffle under the viewer.
  @State private var history = TVChannelHistory.ledger()

  init(model: @autoclosure @escaping () -> TVChannelsModel) {
    _model = StateObject(wrappedValue: model())
  }

  var body: some View {
    RouteStack(tab: .tv) {
      ScrollView {
        TimelineView(.everyMinute) { timeline in
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 20, alignment: .top)],
                    alignment: .leading, spacing: 24) {
            ForEach(sort.sorted(model.channels, history: history)) { channel in
              let play: (() -> Void)? = channel.stream.isEmpty ? nil : {
                navigationState.push(.livePlayer(channel, token: UUID()))
              }
              Button {
                play?()
              } label: {
                ChannelTile(channel: channel,
                            onAir: model.nowPlaying(channelID: channel.id, at: timeline.date),
                            now: timeline.date,
                            playable: play != nil)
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
                let next = model.upcoming(channelID: channel.id, after: timeline.date)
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
          }
          .scenePadding()
        }
      }
      .overlay { statusView }
      .platformNavigationTitle("TV".localized)
      .toolbar {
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
      .onAppear { history = TVChannelHistory.ledger() }
      .onChange(of: sort) { history = TVChannelHistory.ledger() }
      .task { await model.load() }
    }
  }

  @ViewBuilder
  private var statusView: some View {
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
      if let error = model.loadError {
        ContentUnavailableView {
          Label("TV".localized, systemImage: "antenna.radiowaves.left.and.right")
        } description: {
          Text(error.userFacingMessage)
        } actions: {
          Button("Try Again".localized) { Task { await model.fetch() } }
        }
      } else if model.isLoading {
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
          LiveBadge().padding(8).transition(.opacity)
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

  @ViewBuilder
  private var logo: some View {
    switch TVChannelCatalog.bundledLogo(for: channel.id) {
    case .full(let name):
      Image.piraticUI(name).resizable().scaledToFill()
    case .mark(let logo, _):
      Image.piraticUI(logo).resizable().scaledToFit().padding(12)
    case nil:
      CachedRemoteImage(url: channel.logo.flatMap(URL.init(string:)), contentMode: .fit) {
        Text(channel.title).font(.headline).foregroundStyle(.white).padding(8)
      } failure: {
        Text(channel.title).font(.headline).foregroundStyle(.white).padding(8)
      }
      .padding(12)
    }
  }

  private var plate: Color {
    guard let hex = TVChannelCatalog.plateHex(for: channel.id) else { return Color(white: 0.16) }
    return Color(red: Double((hex >> 16) & 0xFF) / 255,
                 green: Double((hex >> 8) & 0xFF) / 255,
                 blue: Double(hex & 0xFF) / 255)
  }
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

/// The red LIVE badge of the TV app's live tiles, for a programme the guide marks live.
private struct LiveBadge: View {
  var body: some View {
    Text("LIVE")
      .font(.caption2.weight(.bold))
      .foregroundStyle(.white)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(Color.red, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
  }
}
#endif
