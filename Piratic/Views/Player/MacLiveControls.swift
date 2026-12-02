//
//  MacLiveControls.swift
//  Piratic
//
//  The Mac's own controls for a live channel (`FeatureFlags.macLiveControls`). AVKit on
//  macOS has no way to be told what a channel is showing: `AVPlayerView` takes no
//  `externalMetadata` and no programme dates (tvOS's `AVKitMetadataIdentifierExactStartDate`
//  is tvOS-only), so its bar is the stream's seekable window and its title is empty. A
//  channel therefore plays with `controlsStyle = .none` and these over the picture, the way
//  UHF and Apple's own TV app draw theirs (Sasha, 2026-12-02): the logo, the channel, the
//  programme, a bar from the programme's start to its end with LIVE where the picture is,
//  and what is on next. Films and series keep AVKit's controls.
//

#if os(macOS)
import AppKit
import AVKit
import Combine
import SwiftUI
import KinoPubBackend
import PiraticUI

/// When the live controls show: on pointer movement over the player, for a few seconds,
/// and for as long as the pointer rests on them or playback is paused — AVKit's own rule.
/// The window's title bar follows this, as it follows AVKit's panel for a film
/// (`MacPlayerWindowChrome`).
@MainActor
final class MacLiveChrome: NSObject, ObservableObject {
  /// The live controls are the player's controls now (a channel, flag on).
  @Published var active = false {
    // Live → film → live in one window: no panel or hold carried over, so the first Esc
    // is not eaten by a panel that is no longer there.
    didSet { if !active, oldValue { reset() } }
  }
  @Published private(set) var visible = true

  /// The pointer is over the controls themselves: they stay.
  var pointerOnControls = false {
    didSet { pointerOnControls ? show() : scheduleHide() }
  }
  var isPaused = false {
    didSet { isPaused ? show() : scheduleHide() }
  }
  /// A panel or popover is open (Info, the guide): the controls stay until it closes
  /// (Esc, or its button again).
  @Published var panelOpen = false {
    didSet { panelOpen ? show() : scheduleHide() }
  }

  /// Nothing may hide the controls now.
  private var held: Bool { pointerOnControls || isPaused || panelOpen }

  static let hideDelay: TimeInterval = 3

  private weak var view: NSView?
  private var trackingArea: NSTrackingArea?
  private var hideTimer: Timer?
  private var keyMonitor: Any?
  /// Space toggles playback, as it does in AVKit's own controls.
  var onTogglePlayback: (() -> Void)?

  func attach(to view: NSView) {
    guard self.view !== view else { return }
    detach()
    self.view = view
    let area = NSTrackingArea(rect: .zero,
                              options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                              owner: self, userInfo: nil)
    view.addTrackingArea(area)
    trackingArea = area
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let bare = event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty
      let isSpace = event.keyCode == 49 && bare
      let isEscape = event.keyCode == 53 && bare
      let windowNumber = event.windowNumber
      let handled = (isSpace || isEscape) && MainActor.assumeIsolated { () -> Bool in
        guard let self, self.active, let window = self.view?.window,
              window.windowNumber == windowNumber,
              !(window.firstResponder is NSText) else { return false }
        if isEscape {
          // Esc closes Info first; with it closed, Esc is the window's (full screen).
          guard self.panelOpen else { return false }
          self.panelOpen = false
          return true
        }
        self.onTogglePlayback?()
        self.show()
        return true
      }
      return handled ? nil : event
    }
#if DEBUG
    // `-PIRATICLivePanel info|guide`: that panel opens with the player, for screenshots.
    if UserDefaults.standard.string(forKey: "PIRATICLivePanel") != nil { panelOpen = true }
#endif
    show()
  }

  func detach() {
    if let trackingArea { view?.removeTrackingArea(trackingArea) }
    trackingArea = nil
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    keyMonitor = nil
    hideTimer?.invalidate()
    hideTimer = nil
    view = nil
  }

  private func reset() {
    panelOpen = false
    pointerOnControls = false
    isPaused = false
    hideTimer?.invalidate()
    hideTimer = nil
  }

  @objc func mouseMoved(with event: NSEvent) { show() }
  @objc func mouseEntered(with event: NSEvent) { show() }
  @objc func mouseExited(with event: NSEvent) {
    guard !held else { return }
    hideTimer?.invalidate()
    hideTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.hide() }
    }
  }

  func show() {
    if !visible { visible = true }
    scheduleHide()
  }

  private func scheduleHide() {
    hideTimer?.invalidate()
    guard !held else { return }
    hideTimer = Timer.scheduledTimer(withTimeInterval: Self.hideDelay, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.hide() }
    }
  }

  private func hide() {
    guard !held, visible else { return }
#if DEBUG
    // `-PIRATICLiveControlsPinned YES`: the controls stay, for screenshots with no pointer.
    if UserDefaults.standard.bool(forKey: "PIRATICLiveControlsPinned") { return }
#endif
    visible = false
    // As AVKit does over a playing film: the pointer leaves with the controls.
    NSCursor.setHiddenUntilMouseMoves(true)
  }
}

/// How the live controls lay out what the channel is showing — a choice in View › Live
/// Channel Controls, so the three can be compared on real channels (Sasha, 2026-12-02).
enum MacLiveControlsStyle: String, CaseIterable, Identifiable {
  /// UHF's: the programme's description right over the bar, no Info button.
  case uhf
  /// The Mac player's: Info and the guide as popovers from buttons in the right capsule,
  /// as AVKit's chapter list.
  case mac
  /// The iPad player's: Info / TV Guide tabs under the bar; a tab swaps the bar for its panel.
  case ipad

  static let storageKey = "macLiveControlsStyle"
  static let standard = MacLiveControlsStyle.uhf

  var id: String { rawValue }

  var title: String {
    switch self {
    case .uhf: "Live_Style_UHF".localized
    case .mac: "Live_Style_Mac".localized
    case .ipad: "Live_Style_iPad".localized
    }
  }
}

/// A panel of the live controls: what is on, and the channel's guide.
private enum LivePanel: String, Hashable {
  case info
  case guide
}

/// The controls themselves, over the picture.
struct MacLiveControls: View {
  @ObservedObject var manager: PlayerManager
  @ObservedObject var chrome: MacLiveChrome
  @AppStorage(MacLiveControlsStyle.storageKey) private var style = MacLiveControlsStyle.standard

  /// The open panel (iPad tabs) or popover (Mac buttons).
  @State private var panel: LivePanel?
  /// The tab drawn selected. It turns white a beat before the panel moves, outside the
  /// layout animation — as on iPad — so the fill never crossfades through grey.
  @State private var highlighted: LivePanel?

  var body: some View {
    if chrome.active, let channel = manager.playItem as? TVChannel {
      ZStack(alignment: .bottom) {
        // The whole picture dims while the controls show, as under AVKit's own.
        Color.black.opacity(0.22)
          .allowsHitTesting(false)
        VStack(spacing: 0) {
          Spacer(minLength: 0)
          content(channel)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .padding(.top, 120)
            .background(alignment: .bottom) {
              // Deeper under a panel: its text runs over the picture.
              LinearGradient(stops: [.init(color: .clear, location: 0),
                                     .init(color: .black.opacity(panelShown ? 0.7 : 0.45),
                                           location: 0.45),
                                     .init(color: .black.opacity(panelShown ? 0.9 : 0.8),
                                           location: 1)],
                             startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            }
            .onHover { chrome.pointerOnControls = $0 }
        }
      }
      .opacity(chrome.visible ? 1 : 0)
      .allowsHitTesting(chrome.visible)
      .animation(.easeInOut(duration: 0.25), value: chrome.visible)
      .environment(\.colorScheme, .dark)
      .onChange(of: manager.isPlaying, initial: true) { _, playing in
        chrome.isPaused = !playing
      }
      // The controls leave with the channel: the next channel starts with nothing open.
      .onDisappear {
        panel = nil
        highlighted = nil
      }
      .onChange(of: panel) { _, open in
        chrome.panelOpen = open != nil
        // Esc, a style change, the DEBUG cycle: the pill follows without a crossfade.
        if highlighted != open {
          var unanimated = Transaction()
          unanimated.disablesAnimations = true
          withTransaction(unanimated) { highlighted = open }
        }
      }
      // The guide's pictures decoded before a row or list asks for them: no logo flash.
      .task(id: manager.liveSchedule) {
        await TVProgrammeArtwork.warm(todaysProgrammes(manager.liveSchedule, now: .now))
      }
      // Esc (the chrome's) closes whatever is open.
      .onChange(of: chrome.panelOpen) { _, open in if !open { panel = nil } }
      .onChange(of: style) { panel = nil }
      // A channel change, or a guide that lost its programme, closes Info.
      .onChange(of: manager.liveProgram == nil) { _, none in
        if none, panel == .info { panel = nil }
      }
#if DEBUG
      .onAppear {
        if let raw = UserDefaults.standard.string(forKey: "PIRATICLivePanel") {
          panel = LivePanel(rawValue: raw)
        }
        // Screen-recording the iPad style's open / switch / close without a pointer.
        if UserDefaults.standard.bool(forKey: "PIRATICLivePanelCycle") {
          Task { @MainActor in
            for next in [LivePanel.info, .guide, .info, nil, .guide, nil] as [LivePanel?] {
              try? await Task.sleep(for: .seconds(1.5))
              panel = next
            }
          }
        }
      }
#endif
    }
  }

  /// An iPad-style panel replaces the bar.
  private var panelShown: Bool { style == .ipad && panel != nil }

  @ViewBuilder
  private func content(_ channel: TVChannel) -> some View {
    // One stack, pinned to the bottom. Opening a tab adds its panel under the tabs, so
    // everything above is pushed up by the panel's height while the title, buttons and
    // bar fade out on the way — the system player's Info on iPad, frame by frame from
    // Sasha's recording (2026-12-02): the pill turns white, then within ~0.3 s the
    // whole stack rises with the panel coming up from under the edge.
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .bottom, spacing: 16) {
          header(channel)
          Spacer(minLength: 16)
          buttons(channel)
        }
        MacLiveTimeline(program: manager.liveProgram, next: manager.liveNextProgram,
                        player: manager.player)
      }
      .opacity(panelShown ? 0 : 1)
      .allowsHitTesting(!panelShown)
      .accessibilityHidden(panelShown)
      if style == .ipad {
        tabs
        if let panel {
          // Inner identity per tab: switching tabs slides the content sideways; the
          // outer transition is the panel rising with the stack on open and close.
          ZStack(alignment: .topLeading) {
            panelContent(panel, channel: channel)
              .id(panel)
              // Pages in tab order: Info lives to the left of the guide. Fixed per page,
              // not per switch — a leaving view keeps the transition of its last render.
              .transition(.move(edge: panel == .info ? .leading : .trailing))
          }
          // One height for both tabs: a switch only pages sideways, the stack above
          // stays where it is and the leaving page is not re-laid out mid-slide.
          .frame(maxWidth: .infinity, minHeight: 190, maxHeight: 190, alignment: .topLeading)
          .clipped()
          .transition(.move(edge: .bottom))
        }
      }
    }
    .foregroundStyle(.primary)
    .animation(.smooth(duration: 0.3), value: panel)
    .animation(.smooth(duration: 0.3), value: style)
  }

  @ViewBuilder
  private func panelContent(_ panel: LivePanel, channel: TVChannel) -> some View {
    switch panel {
    case .info:
      if let program = manager.liveProgram {
        TVProgrammeInfoView(channel: channel, program: program, artworkWidth: 280,
                            summaryLineLimit: 5, large: true)
      }
    case .guide:
      LiveGuideRow(channel: channel, schedule: manager.liveSchedule)
    }
  }

  /// The logo, the channel, the programme — and under UHF, what it is about.
  private func header(_ channel: TVChannel) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      MacLiveChannelLogo(channel: channel)
        .frame(width: 96, height: 54)
      HStack(spacing: 8) {
        // «Прямой эфир» is about the programme, so it sits with it, never on the bar.
        if manager.liveProgram?.isLiveBroadcast == true {
          TVLiveBadge()
        }
        if style == .uhf, let program = manager.liveProgram {
          Text(verbatim: "\(channel.title) · \(TVProgrammeInfoView.hours(program))")
        } else {
          Text(channel.title)
        }
      }
      .font(.headline)
      .foregroundStyle(.secondary)
      Text(manager.liveProgram?.displayTitle ?? channel.title)
        .font(.title.bold())
        .lineLimit(2)
      if style == .uhf, let summary = manager.liveProgram?.summary {
        Text(summary)
          .font(.title3)
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .frame(maxWidth: 760, alignment: .leading)
      }
    }
  }

  private func buttons(_ channel: TVChannel) -> some View {
    HStack(spacing: 10) {
      if style != .ipad {
        // The Mac player's right capsule: the guide (and Info), each a popover over its
        // button, as AVKit's chapter list.
        HStack(spacing: 2) {
          capsuleButton(.guide, symbol: "list.bullet", help: "TV Guide".localized) {
            LiveGuideList(channel: channel, schedule: manager.liveSchedule)
          }
          if style == .mac, let program = manager.liveProgram {
            capsuleButton(.info, symbol: "info.circle", help: "Info".localized) {
              TVProgrammeInfoView(channel: channel, program: program, artworkWidth: 220)
                .padding(16)
                .frame(width: 560)
            }
          }
        }
        .padding(.horizontal, 6)
        .piraticPlayerGlass(in: .capsule)
      }
      Button {
        manager.isPlaying ? manager.player.pause() : manager.player.play()
      } label: {
        Image(systemName: manager.isPlaying ? "pause.fill" : "play.fill")
          .font(.title)
          .frame(width: 36, height: 36)
      }
      .buttonStyle(.glass)
      .buttonBorderShape(.circle)
      .help(manager.isPlaying ? "Pause" : "Play")
      MacLiveVolume(player: manager.player)
      MacRoutePicker(player: manager.player)
        .frame(width: 32, height: 32)
        .padding(8)
        .piraticPlayerGlass(in: .circle)
        .help("AirPlay")
    }
    .controlSize(.extraLarge)
  }

  /// A plain icon in the right capsule that opens its popover above itself.
  private func capsuleButton<Content: View>(_ which: LivePanel, symbol: String, help: String,
                                            @ViewBuilder popover: @escaping () -> Content) -> some View {
    Button {
      panel = panel == which ? nil : which
    } label: {
      Image(systemName: symbol)
        .font(.title2)
        .frame(width: 40, height: 40)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
    .popover(isPresented: Binding(get: { panel == which },
                                  set: { if !$0, panel == which { panel = nil } }),
             arrowEdge: .top) {
      popover()
        .environment(\.colorScheme, .dark)
    }
  }

  /// The iPad player's tabs under the bar: Info and the guide.
  private var tabs: some View {
    HStack(spacing: 10) {
      if manager.liveProgram != nil {
        tab("Info".localized, .info)
      }
      tab("TV Guide".localized, .guide)
    }
  }

  /// One view whether selected or not: swapping `.glass` for `.glassProminent` made a new
  /// button, which landed at its end position while the rest of the stack was still
  /// rising. The white fill sits over the glass instead, as the iPad's selected pill.
  private func tab(_ title: String, _ which: LivePanel) -> some View {
    let selected = highlighted == which
    return Button {
      let next: LivePanel? = panel == which ? nil : which
      highlighted = next
      // Next turn: the white lands first, unanimated; then the stack moves.
      Task { @MainActor in panel = next }
    } label: {
      Text(title)
        .font(.headline)
        .foregroundStyle(selected ? Color.black : Color.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Capsule().fill(.white).opacity(selected ? 1 : 0))
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .piraticPlayerGlass(in: .capsule)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// Today's programmes from the guide, with the one on air (and any later today).
private func todaysProgrammes(_ schedule: [EPGProgram], now: Date) -> [EPGProgram] {
  let calendar = Calendar.current
  return schedule
    .filter { calendar.isDateInToday($0.start) || $0.isLive(at: now) }
    .sorted { $0.start < $1.start }
}

/// The guide as a list in a popover, as Kinopoisk's «Телепрограмма»: the time, the
/// programme; the one on now marked, with its picture and how much is left; those gone
/// greyed. Scrolled to now.
private struct LiveGuideList: View {
  let channel: TVChannel
  let schedule: [EPGProgram]
  /// Scrolled to what is on once, when the guide first knows it; after that the list
  /// stays wherever the viewer put it.
  @State private var scrolledToNow = false

  var body: some View {
    // Its own minute clock: «Идёт сейчас», time left, the bar and the greyed past
    // move on even while the schedule itself stays the same.
    TimelineView(.everyMinute) { context in
      let now = context.date
      let programmes = todaysProgrammes(schedule, now: now)
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(programmes, id: \.start) { program in
              row(program, now: now)
                .id(program.start)
              Divider().padding(.leading, 76)
            }
          }
          .padding(.vertical, 6)
        }
        .onChange(of: programmes.first(where: { $0.isLive(at: now) })?.start, initial: true) { _, live in
          guard !scrolledToNow, let live else { return }
          scrolledToNow = true
          proxy.scrollTo(live, anchor: .center)
        }
      }
      .frame(width: 440, height: 460)
      .overlay {
        if programmes.isEmpty {
          ContentUnavailableView("No programme guide".localized, systemImage: "list.bullet")
        }
      }
    }
  }

  private func row(_ program: EPGProgram, now: Date) -> some View {
    let live = program.isLive(at: now)
    let past = program.stop <= now
    return HStack(alignment: .top, spacing: 14) {
      Text(program.start.formatted(date: .omitted, time: .shortened))
        .monospacedDigit()
        .fontWeight(live ? .semibold : .regular)
        .frame(width: 48, alignment: .leading)
      VStack(alignment: .leading, spacing: 4) {
        if live {
          HStack(spacing: 5) {
            Circle().fill(.red).frame(width: 6, height: 6)
            Text("On Now".localized)
          }
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        Text(program.displayTitle)
          .fontWeight(live ? .semibold : .regular)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if live {
        TVProgrammeArtwork(channel: channel, program: program)
          .overlay(alignment: .bottom) { TVProgrammeProgress(program: program, now: now) }
          .frame(width: 128)
      }
    }
    .foregroundStyle(past ? .secondary : .primary)
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(live ? Color.white.opacity(0.08) : .clear)
  }
}

/// The guide as a row of programmes, as the iPad player's «Continue Watching» row.
private struct LiveGuideRow: View {
  let channel: TVChannel
  let schedule: [EPGProgram]
  /// As the list: to the programme on now once, then the viewer's.
  @State private var scrolledToNow = false

  var body: some View {
    // Its own minute clock: «Идёт сейчас», time left, the bar and the greyed past
    // move on even while the schedule itself stays the same.
    TimelineView(.everyMinute) { context in
      let now = context.date
      let programmes = todaysProgrammes(schedule, now: now).filter { $0.stop > now }
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          LazyHStack(alignment: .top, spacing: 16) {
            ForEach(programmes, id: \.start) { program in
              card(program, now: now).id(program.start)
            }
          }
          .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .onChange(of: programmes.first?.start, initial: true) { _, first in
          guard !scrolledToNow, let first else { return }
          scrolledToNow = true
          proxy.scrollTo(first, anchor: .leading)
        }
      }
      .frame(height: 190)
    }
  }

  private func card(_ program: EPGProgram, now: Date) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      TVProgrammeArtwork(channel: channel, program: program)
        .overlay(alignment: .bottom) {
          if program.isLive(at: now) { TVProgrammeProgress(program: program, now: now) }
        }
      Text(program.displayTitle)
        .font(.headline)
        .lineLimit(1)
      Text(program.isLive(at: now) ? "On Now".localized
                                    : program.start.formatted(date: .omitted, time: .shortened))
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
    .frame(width: 220)
  }
}

/// The bar: the programme from its start to its end, filled to where the picture is (the
/// stream's own clock when it carries one, else now), and what is on next at the end.
/// LIVE stays in one place at the bar's right end, where a film shows its time left — as
/// the system player does for a live stream, never riding along the bar (Sasha,
/// 2026-12-02). No programme known: LIVE alone.
private struct MacLiveTimeline: View {
  let program: EPGProgram?
  let next: EPGProgram?
  let player: AVPlayer

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let at = player.currentItem?.currentDate() ?? context.date
      HStack(spacing: 12) {
        if let program {
          Text(program.start.formatted(date: .omitted, time: .shortened))
            .monospacedDigit()
          bar(fraction: fraction(of: program, at: at))
          Text(endLabel(program))
            .lineLimit(1)
            .monospacedDigit()
        } else {
          Spacer(minLength: 0)
        }
        // Read here, every tick: the button alone, with the same player, is not re-run.
        MacLiveEdgeButton(player: player, atEdge: MacLiveEdgeButton.isAtLiveEdge(player))
      }
      .font(.callout.weight(.medium))
      .padding(.horizontal, 18)
      .padding(.vertical, 10)
      .piraticPlayerGlass(in: .capsule)
    }
  }

  private func bar(fraction: Double) -> some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.25))
        Capsule().fill(.white).frame(width: max(6, proxy.size.width * fraction))
      }
      .frame(height: 6)
      .frame(maxHeight: .infinity)
    }
    .frame(height: 16)
    .accessibilityElement()
    .accessibilityLabel("Programme progress")
    .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
  }

  private func fraction(of program: EPGProgram, at date: Date) -> Double {
    let length = program.stop.timeIntervalSince(program.start)
    guard length > 0 else { return 1 }
    return min(max(date.timeIntervalSince(program.start) / length, 0), 1)
  }

  private func endLabel(_ program: EPGProgram) -> String {
    let end = program.stop.formatted(date: .omitted, time: .shortened)
    guard let next, abs(next.start.timeIntervalSince(program.stop)) < 60 else { return end }
    return "\(end) – \(next.displayTitle)"
  }
}

/// LIVE: red while the picture is at the stream's live edge; grey once it has fallen
/// behind (paused, or a stall), and then a click jumps back to the edge — the system
/// player's live indicator. Re-read every second by the timeline around it.
private struct MacLiveEdgeButton: View {
  let player: AVPlayer
  let atEdge: Bool

  /// How far under the seekable end still counts as live. Measured on a kino.pub channel
  /// (2026-12-02): AVPlayer already holds the seekable end at its own distance from live
  /// (18 s, three segments), and playing at the edge reads within a segment of it.
  private static let tolerance: Double = 10

  var body: some View {
    Button {
      guard let end = Self.liveEdge(player) else { return }
      player.seek(to: end, toleranceBefore: .positiveInfinity, toleranceAfter: .zero) { _ in
        player.play()
      }
    } label: {
      HStack(spacing: 5) {
        Circle().frame(width: 8, height: 8)
        Text("LIVE")
      }
      .font(.caption.weight(.bold))
      .foregroundStyle(atEdge ? Color.red : Color.secondary)
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .disabled(atEdge)
    .help(atEdge ? "" : "Go to Live".localized)
    .accessibilityLabel(atEdge ? "LIVE" : "Go to Live".localized)
  }

  private static func liveEdge(_ player: AVPlayer) -> CMTime? {
    guard let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue,
          range.end.isNumeric else { return nil }
    return range.end
  }

  static func isAtLiveEdge(_ player: AVPlayer) -> Bool {
    guard player.rate != 0 else { return false }
    guard let end = liveEdge(player), let item = player.currentItem else { return true }
    return end.seconds - item.currentTime().seconds <= tolerance
  }
}

/// Mute and a short volume slider, the player's own volume (not the system's), as AVKit's.
private struct MacLiveVolume: View {
  let player: AVPlayer
  @State private var volume: Float = 1
  @State private var muted = false

  var body: some View {
    HStack(spacing: 8) {
      Button {
        muted.toggle()
        player.isMuted = muted
      } label: {
        Image(systemName: muted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
          .font(.title3)
          .frame(width: 28, height: 28)
      }
      .help(muted ? "Unmute" : "Mute")
      Slider(value: $volume, in: 0...1)
        .frame(width: 90)
        .controlSize(.small)
        .tint(.white)
        .onChange(of: volume) { _, value in
          player.volume = value
          if muted, value > 0 { muted = false; player.isMuted = false }
        }
    }
    .onAppear {
      volume = player.volume
      muted = player.isMuted
    }
  }
}

/// AVKit's AirPlay button, the one `AVPlayerView` draws in its own controls.
private struct MacRoutePicker: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context: Context) -> AVRoutePickerView {
    let view = AVRoutePickerView()
    view.player = player
    view.isRoutePickerButtonBordered = false
    return view
  }

  func updateNSView(_ nsView: AVRoutePickerView, context: Context) {
    if nsView.player !== player { nsView.player = player }
  }
}

/// The channel's logo on its plate, as its tile on the TV page has it.
private struct MacLiveChannelLogo: View {
  let channel: TVChannel

  var body: some View {
    ZStack {
      plate
      logo
    }
    .clipShape(.rect(cornerRadius: 8))
  }

  private var logo: some View { TVChannelLogoPlate.logo(for: channel) }

  private var plate: Color { TVChannelLogoPlate.plate(for: channel) }
}
#endif
