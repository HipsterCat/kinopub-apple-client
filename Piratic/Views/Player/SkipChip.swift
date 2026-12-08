//
//  SkipChip.swift
//  Piratic
//
//  The skip control on iOS and the Mac, where AVKit has no `contextualActions`.
//  Ordinary glass, so it sits with the player chrome instead of shouting over it.
//  A short dissolve in and out: on iPhone and iPad it gives way to the chrome; on the Mac
//  it stays for as long as there is something to skip (`SkipChipVisibility.Rule`).
//

import SwiftUI
import KinoPubBackend
import PiraticMedia
import PiraticUI

#if !os(tvOS)

struct SkipChipOverlay: View {
  @ObservedObject var manager: PlayerManager
  @ObservedObject var chrome: PlayerChromeMonitor
  /// Where the buttons are, for the pass-through host. Not observed: nothing redraws from it.
  var hitRegions: SkipHitRegions

  @AppStorage(SkipChipPreferences.styleKey) private var styleRaw = SkipAutoStyle.apple.rawValue
  @AppStorage(SkipChipPreferences.cancelKey) private var cancelRaw = SkipCancelStyle.dismiss.rawValue
  @AppStorage(SkipChipPreferences.delayKey) private var delaySeconds = SkipChipPreferences.defaultDelay

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var style: SkipAutoStyle { SkipAutoStyle(rawValue: styleRaw) ?? .apple }
  private var cancel: SkipCancelStyle { SkipCancelStyle(rawValue: cancelRaw) ?? .dismiss }
  private var delay: Double { Double(delaySeconds) }

  private var shown: Bool {
    SkipChipVisibility.shown(hasOffer: manager.skipOffer != nil,
                             controlsVisible: chrome.controlsVisible,
                             menuActive: chrome.menuActive)
  }

  private var ahead: SkipAheadContent { manager.skipAheadContent() }

  private var pipWanted: Bool { shown && style == .pictureInPicture }

  private var dissolve: Animation {
    reduceMotion ? .linear(duration: 0.01) : .easeOut(duration: 0.22)
  }

  var body: some View {
    ZStack {
      if style == .pictureInPicture {
        pictureInPictureCaption
          .modifier(SkipShown(shown: shown, dissolve: dissolve))
      }
      VStack(spacing: 0) {
        if style == .banner {
          banner
            .padding(.top, 28)
            .padding(.horizontal, 24)
            .modifier(SkipShown(shown: shown, dissolve: dissolve))
        }
        Spacer(minLength: 0)
          .allowsHitTesting(false)
        HStack(spacing: 10) {
          Spacer(minLength: 0)
            .allowsHitTesting(false)
          if style != .banner {
            chipRow
              .modifier(SkipShown(shown: shown, dissolve: dissolve))
          }
        }
        .padding(.trailing, 24)
        .padding(.bottom, 88)
      }
    }
#if os(iOS) || os(visionOS)
    .overlay(alignment: .topTrailing) {
      PlayerChaptersButton(manager: manager, chrome: chrome, hitRegions: hitRegions)
    }
#endif
    .coordinateSpace(.named(SkipHitRegions.space))
    .onChange(of: shown, initial: true) { _, shown in
      hitRegions.enabled = shown
    }
    .environment(\.colorScheme, .dark)
    .onChange(of: pipWanted, initial: true) { _, wanted in
      chrome.setPictureInPicture(active: wanted, artworkURL: ahead.artworkURL)
    }
    .onChange(of: ahead.artworkURL) { _, url in
      guard pipWanted else { return }
      chrome.setPictureInPicture(active: true, artworkURL: url)
    }
  }

  private var chipRow: some View {
    HStack(spacing: 10) {
      if cancel == .watchCredits {
        watchCreditsButton
      }
      skipButton
      if cancel == .dismiss {
        dismissButton
      }
    }
    // One control size for the row: the system gives Skip's capsule and ✕'s circle the
    // same height (macOS draws a fixed-height bezel for a size, whatever the label).
    .controlSize(.extraLarge)
  }

  private var skipButton: some View {
    Button(action: { manager.performSkip() }) {
      skipLabel
        .font(.headline)
        .padding(.horizontal, 6)
        .modifier(SkipProgressDecoration(style: style, fractionLeft: manager.skipCountdownLeft))
    }
    .modifier(SkipGlassProminence(prominent: cancel.skipIsProminent))
    // macOS glass draws a rounded rectangle by default; iOS is a capsule already.
    .buttonBorderShape(.capsule)
    .accessibilityLabel(accessibilityTitle)
    .accessibilityIdentifier("player.skip")
    .skipHitRegion("skip", in: hitRegions)
  }

  private var dismissButton: some View {
    Button(action: { manager.dismissSkip() }) {
      Image(systemName: "xmark")
        .font(.headline)
    }
    .buttonStyle(.glass)
    .buttonBorderShape(.circle)
    .accessibilityLabel("Player_SkipDismiss".localized)
    .accessibilityIdentifier("player.skip.cancel")
    .skipHitRegion("dismiss", in: hitRegions)
  }

  private var watchCreditsButton: some View {
    Button(action: { manager.dismissSkip() }) {
      Text("Player_WatchCredits".localized)
        .font(.headline)
    }
    .buttonStyle(.plain)
    .foregroundStyle(.white)
    .accessibilityIdentifier("player.skip.cancel")
    .skipHitRegion("watchCredits", in: hitRegions)
  }

  @ViewBuilder
  private var skipLabel: some View {
    switch style {
    case .countdown:
      Label(PlaybackSkip.countdownLabel(countdownLeft: manager.skipCountdownLeft, delay: delay),
            systemImage: skipSymbolName)
    case .ring:
      HStack(spacing: 8) {
        CircularProgressRing(progress: manager.skipCountdownLeft, color: .white, track: .white.opacity(0.28))
          .frame(width: 18, height: 18)
        Label(PlaybackSkip.title, systemImage: skipSymbolName)
      }
    default:
      Label(PlaybackSkip.title, systemImage: skipSymbolName)
    }
  }

  private var skipSymbolName: String {
    guard let offer = manager.skipOffer else { return "forward.fill" }
    return PlaybackSkip.symbolName(for: offer, durationSeconds: manager.skipDurationSeconds)
  }

  private var banner: some View {
    HStack(alignment: .center, spacing: 12) {
      Button(action: { manager.performSkip() }) {
        VStack(alignment: .leading, spacing: 6) {
          Text("Player_SkipNext".localized)
            .font(.caption)
            .foregroundStyle(.secondary)
          Text(ahead.title)
            .font(.headline)
            .lineLimit(2)
          SkipProgressBar(fractionElapsed: 1 - manager.skipCountdownLeft)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 420, alignment: .leading)
      }
      .modifier(SkipGlassProminence(prominent: cancel.skipIsProminent))
      .accessibilityLabel(accessibilityTitle)
      .accessibilityIdentifier("player.skip")
      .skipHitRegion("banner", in: hitRegions)
      if cancel == .watchCredits {
        watchCreditsButton
      } else {
        dismissButton
      }
    }
  }

  /// Leading caption over the artwork. The shrunk video sits trailing, under this overlay.
  private var pictureInPictureCaption: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Player_SkipNext".localized)
        .font(.caption)
        .foregroundStyle(.white.opacity(0.8))
      Text(ahead.title)
        .font(.title3.weight(.semibold))
        .foregroundStyle(.white)
        .lineLimit(3)
      SkipProgressBar(fractionElapsed: 1 - manager.skipCountdownLeft)
        .frame(maxWidth: 280)
    }
    .padding(28)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
  }

  private var accessibilityTitle: String {
    guard let offer = manager.skipOffer else { return PlaybackSkip.title }
    return PlaybackSkip.accessibilityTitle(for: offer.kind)
  }
}

/// The skip parts fade with the offer; the Chapters button beside them has its own rule.
private struct SkipShown: ViewModifier {
  let shown: Bool
  let dissolve: Animation

  func body(content: Content) -> some View {
    content
      .opacity(shown ? 1 : 0)
      .animation(dissolve, value: shown)
      .allowsHitTesting(shown)
  }
}

#if os(iOS) || os(visionOS)
/// A concert's songs on iPhone and iPad, as the Apple TV app's Chapters popover on the Mac:
/// a frame, the song's name and where it starts; a tap plays from there.
///
/// **Apple API limitation:** AVKit on iOS draws no chapters at all — not the HLS JSON
/// chapters the master carries (the Mac's `AVPlayerView` lists those, `HLSChapters`),
/// not even an MP4's own (iPadOS 26) — and has no menu of its own to add to
/// (`transportBarCustomMenuItems` is tvOS only). So this glass button rides with the
/// player chrome and leaves with it, in the empty middle of AVKit's top row. Re-check on the next SDK.
struct PlayerChaptersButton: View {
  @ObservedObject var manager: PlayerManager
  @ObservedObject var chrome: PlayerChromeMonitor
  var hitRegions: SkipHitRegions

  @State private var isPresented = false
  /// A finger is on the button (and a moment after it lifts). While the video plays,
  /// AVKit's own tap-to-hide sees the same tap and hides its controls before our action
  /// runs; without this the button would fade and stop hit-testing mid-tap.
  @GestureState private var isPressing = false
  /// The moment after the finger lifts; a cancelled touch resets `isPressing` on its own.
  @State private var isLingering = false
  @State private var releaseTask: Task<Void, Never>?
  /// The key window's safe area, re-read after each size change: during a rotation the
  /// new size arrives before the window's insets move, so a read at layout time is stale.
  @State private var windowSafeArea = Self.keyWindowSafeArea()
  @State private var safeAreaTask: Task<Void, Never>?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var shown: Bool {
    !manager.playerChapters.isEmpty && manager.playbackState == .ready
      && (isPresented || isPressing || isLingering || (chrome.controlsVisible && !chrome.menuActive))
  }

  /// AVKit's top row: Close and AirPlay leading, mute trailing, one 44 pt row (measured on
  /// iPhone 18 Pro / iPad Air sims, 27.3). Its top is the safe area's top, but at least
  /// 24 pt on a landscape iPhone, where the safe top is 0; mute's trailing edge is the
  /// safe area's right, but at least 21 pt (iPhone) / 10 pt (iPad) from the screen edge.
  /// The button sits 8 pt left of mute, in the
  /// row's empty middle — the bottom row has the title, «…» and the speed/audio pill,
  /// whose widths change with the title and the stream. The host ignores the safe area,
  /// so it is read off the window.
  private var rowInsets: EdgeInsets {
    let safe = windowSafeArea
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    let top = phone ? max(safe.top, 24) : safe.top
    let edge = max(safe.right, phone ? 21 : 10)
    return EdgeInsets(top: top, leading: 0, bottom: 0, trailing: edge + 44 + 8)
  }

  var body: some View {
    button
      .padding(rowInsets)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
      .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
        // Read again once the rotation has settled the window's insets.
        safeAreaTask?.cancel()
        safeAreaTask = Task {
          for delay in [0, 100, 400] {
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            let insets = Self.keyWindowSafeArea()
            if insets != windowSafeArea { windowSafeArea = insets }
          }
        }
      }
  }

  private static func keyWindowSafeArea() -> UIEdgeInsets {
    UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets ?? .zero
  }

  private var button: some View {
    Button {
      isPresented = true
    } label: {
      Image(systemName: "list.bullet")
        .font(.headline)
    }
    .buttonStyle(.glass)
    .buttonBorderShape(.circle)
    .controlSize(.large)
    .frame(width: 44, height: 44)
    .simultaneousGesture(
      DragGesture(minimumDistance: 0)
        .updating($isPressing) { _, pressing, _ in pressing = true }
        .onEnded { _ in
          releaseTask?.cancel()
          isLingering = true
          releaseTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            isLingering = false
          }
        }
    )
    .accessibilityLabel("Player_Chapters".localized)
    .accessibilityIdentifier("player.chapters")
    .popover(isPresented: $isPresented) {
      PlayerChaptersList(chapters: manager.playerChapters,
                         current: manager.currentChapterStart) { chapter in
        isPresented = false
        manager.playChapter(chapter)
      }
      .presentationCompactAdaptation(.popover)
      .onDisappear { chrome.ownPopoverOpen = false }
      // Dark like AVKit's own «…» menu beside it, whatever the system appearance.
      .preferredColorScheme(.dark)
    }
    // Open at once; closed only when the list has left the screen, so its dismissal
    // animation is never taken for an AVKit menu.
    .onChange(of: isPresented) { _, open in if open { chrome.ownPopoverOpen = true } }
    .onDisappear { chrome.ownPopoverOpen = false }
    .modifier(ChaptersHitRegion(regions: hitRegions, enabled: shown))
    .opacity(shown ? 1 : 0)
    .animation(reduceMotion ? .linear(duration: 0.01) : .easeOut(duration: 0.22), value: shown)
    .allowsHitTesting(shown)
  }
}

/// Reports the button's frame under its own switch, apart from the skip chips'.
private struct ChaptersHitRegion: ViewModifier {
  let regions: SkipHitRegions
  let enabled: Bool

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGRect.self) { proxy in
        proxy.frame(in: .named(SkipHitRegions.space))
      } action: { frame in
        regions.set(frame, for: SkipHitRegions.chaptersID)
      }
      .onChange(of: enabled, initial: true) { _, enabled in
        regions.chaptersEnabled = enabled
      }
      .onDisappear {
        regions.remove(SkipHitRegions.chaptersID)
        regions.chaptersEnabled = false
      }
  }
}

/// The list in the popover: Apple TV's rows — a 16:9 frame, the name, the start time.
private struct PlayerChaptersList: View {
  let chapters: [HLSChapters.Chapter]
  let current: TimeInterval?
  let onPick: (HLSChapters.Chapter) -> Void

  @ScaledMetric(relativeTo: .headline) private var thumbWidth: CGFloat = 112

  var body: some View {
    ScrollViewReader { proxy in
      List(chapters, id: \.start) { chapter in
        Button {
          onPick(chapter)
        } label: {
          HStack(spacing: 14) {
            CachedRemoteImage(url: chapter.image, contentMode: .fill) {
              Color.secondary.opacity(0.2)
            } failure: {
              Color.secondary.opacity(0.2)
            }
            .frame(width: thumbWidth, height: thumbWidth * 9 / 16)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
              Text(chapter.title)
                .font(.headline)
                .lineLimit(1)
              Text(Self.time(chapter.start))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(chapter.start == current ? Color.white.opacity(0.2) : Color.clear)
        .id(chapter.start)
        .accessibilityAddTraits(chapter.start == current ? .isSelected : [])
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .frame(minWidth: 340, idealWidth: 380, minHeight: 300, idealHeight: 520)
      .onAppear {
        if let current { proxy.scrollTo(current, anchor: .center) }
      }
    }
    .environment(\.colorScheme, .dark)
  }

  static func time(_ seconds: TimeInterval) -> String {
    let duration = Swift.Duration.seconds(Int(seconds.rounded(.down)))
    return duration.formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
  }
}
#endif

/// The chip's host covers the whole player and passes every touch through to AVKit
/// except those on a button. A hosting view answers `hitTest` with itself for any
/// point over SwiftUI content, buttons or not, so the host cannot tell a button from
/// empty space on its own: the buttons report their frames here instead.
@MainActor
final class SkipHitRegions {
  nonisolated static let space = "skip.chip"

  var enabled = false
  /// The Chapters button (iPhone, iPad) shows on its own rule, not with the skip offer.
  var chaptersEnabled = false
  nonisolated static let chaptersID = "chapters"
  private var rects: [String: CGRect] = [:]

  func set(_ rect: CGRect, for id: String) {
    rects[id] = rect
  }

  func remove(_ id: String) {
    rects[id] = nil
  }

  /// `point` in the hosting view's coordinates, which is the overlay's root space.
  func contains(_ point: CGPoint) -> Bool {
    rects.contains { id, rect in
      (id == Self.chaptersID ? chaptersEnabled : enabled) && rect.insetBy(dx: -6, dy: -6).contains(point)
    }
  }
}

private extension View {
  func skipHitRegion(_ id: String, in regions: SkipHitRegions) -> some View {
    modifier(SkipHitRegionReporter(id: id, regions: regions))
  }
}

/// Reports a button's frame, and reports it again each time the button appears.
/// The Mac host moves between windows (AVKit's full screen takes the content view
/// along), and each move is a disappear and an appear with the same geometry:
/// `onGeometryChange` alone stays quiet, so the frame removed on disappear never came
/// back and clicks on Skip / ✕ in full screen went nowhere (probed on macOS 27.2).
private struct SkipHitRegionReporter: ViewModifier {
  let id: String
  let regions: SkipHitRegions
  @State private var appearance = 0

  private struct Report: Equatable, Sendable {
    var frame: CGRect
    var appearance: Int
  }

  func body(content: Content) -> some View {
    let appearance = appearance
    content
      .onGeometryChange(for: Report.self) { proxy in
        Report(frame: proxy.frame(in: .named(SkipHitRegions.space)), appearance: appearance)
      } action: { report in
        regions.set(report.frame, for: id)
      }
      .onAppear { self.appearance &+= 1 }
      .onDisappear { regions.remove(id) }
  }
}

/// `.glass` and `.glassProminent` are different style types, so a ternary cannot
/// pick one. Watch Credits is the case that makes Skip prominent.
private struct SkipGlassProminence: ViewModifier {
  var prominent: Bool

  func body(content: Content) -> some View {
    if prominent {
      content.buttonStyle(.glassProminent)
    } else {
      content.buttonStyle(.glass)
    }
  }
}
private struct SkipProgressDecoration: ViewModifier {
  let style: SkipAutoStyle
  /// 1 is a full countdown still to run, 0 is the moment it skips.
  let fractionLeft: Double

  func body(content: Content) -> some View {
    content
      .background(alignment: .leading) {
        if style == .fill {
          GeometryReader { geo in
            Color.white.opacity(0.5)
              .frame(width: max(0, geo.size.width * fractionLeft))
          }
        }
      }
      .overlay(alignment: .bottom) {
        if style == .stroke {
          GeometryReader { geo in
            VStack(spacing: 0) {
              Spacer(minLength: 0)
              Color.white
                .frame(width: max(0, geo.size.width * (1 - fractionLeft)), height: 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
      }
      .clipShape(Capsule())
      .animation(.linear(duration: 0.25), value: fractionLeft)
  }
}

private struct SkipProgressBar: View {
  let fractionElapsed: Double

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.28))
        Capsule()
          .fill(.white)
          .frame(width: max(0, geo.size.width * min(max(fractionElapsed, 0), 1)))
      }
    }
    .frame(height: 3)
    .accessibilityHidden(true)
    .animation(.linear(duration: 0.25), value: fractionElapsed)
  }
}

struct SkipAheadContent: Equatable {
  var title: String
  var artworkURL: URL?
}

extension PlayerManager {

  /// What an automatic skip is heading toward: the next episode when the credits
  /// close this one, otherwise the film still playing (the part after the intro).
  func skipAheadContent() -> SkipAheadContent {
    let series = AppContext.shared.localProgressStore.snapshot(for: playItem.metadata.id)
    if skipOffer?.kind == .credits,
       case .playNext(let next) = PlaybackEnd.action(playing: playItem,
                                                    series: series,
                                                    policy: PlaybackPreferences.policy) {
      let title = EpisodeText(season: next.seasonNumber, number: next.number, name: next.title)
        .text(for: .continueWatchingCard)
      let still = next.thumbnail.isEmpty ? nil : URL(string: next.thumbnail)
      return SkipAheadContent(title: title, artworkURL: still ?? series?.skipPosterURL)
    }
    let title = displayTitle ?? PlaybackSkip.title
    if let episode = playItem as? Episode, !episode.thumbnail.isEmpty, let url = URL(string: episode.thumbnail) {
      return SkipAheadContent(title: title, artworkURL: url)
    }
    let poster = (playItem as? MediaItem)?.skipPosterURL ?? series?.skipPosterURL
    return SkipAheadContent(title: title, artworkURL: poster)
  }
}

private extension MediaItem {
  var skipPosterURL: URL? {
    guard let raw = posters.wideURL, !raw.isEmpty else { return nil }
    return URL(string: raw)
  }
}

/// Full-bleed still drawn behind the shrunk player.
struct SkipArtworkFill: View {
  let url: URL?

  var body: some View {
    CachedRemoteImage(url: url, contentMode: .fill) {
      Color.black
    } failure: {
      Color.black
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
  }
}

#endif
