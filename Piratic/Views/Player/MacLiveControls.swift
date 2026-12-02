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
  @Published var active = false
  @Published private(set) var visible = true

  /// The pointer is over the controls themselves: they stay.
  var pointerOnControls = false {
    didSet { pointerOnControls ? show() : scheduleHide() }
  }
  var isPaused = false {
    didSet { isPaused ? show() : scheduleHide() }
  }
  /// The Info panel is open: the controls stay until it closes (Esc, or Info again).
  @Published var infoOpen = false {
    didSet { infoOpen ? show() : scheduleHide() }
  }

  /// Nothing may hide the controls now.
  private var held: Bool { pointerOnControls || isPaused || infoOpen }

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
          guard self.infoOpen else { return false }
          self.infoOpen = false
          return true
        }
        self.onTogglePlayback?()
        self.show()
        return true
      }
      return handled ? nil : event
    }
#if DEBUG
    // `-PIRATICLiveInfoOpen YES`: Info opens with the player, for screenshots.
    if UserDefaults.standard.bool(forKey: "PIRATICLiveInfoOpen") { infoOpen = true }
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

/// The controls themselves, over the bottom of the picture.
struct MacLiveControls: View {
  @ObservedObject var manager: PlayerManager
  @ObservedObject var chrome: MacLiveChrome

  var body: some View {
    if chrome.active, let channel = manager.playItem as? TVChannel {
      VStack(spacing: 0) {
        Spacer(minLength: 0)
        panel(channel)
          .padding(.horizontal, 20)
          .padding(.bottom, 24)
          .padding(.top, 120)
          .background(alignment: .bottom) {
            // The picture darkens under the text, as under AVKit's own title.
            // Deeper under Info: its text runs over the picture.
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: .black.opacity(chrome.infoOpen ? 0.7 : 0.45),
                                         location: 0.45),
                                   .init(color: .black.opacity(chrome.infoOpen ? 0.9 : 0.8),
                                         location: 1)],
                           startPoint: .top, endPoint: .bottom)
              .allowsHitTesting(false)
          }
          .onHover { chrome.pointerOnControls = $0 }
      }
      .opacity(chrome.visible ? 1 : 0)
      .allowsHitTesting(chrome.visible)
      .animation(.easeInOut(duration: 0.25), value: chrome.visible)
      .environment(\.colorScheme, .dark)
      .onChange(of: manager.isPlaying, initial: true) { _, playing in
        chrome.isPaused = !playing
      }
    }
  }

  private func panel(_ channel: TVChannel) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if chrome.infoOpen, let program = manager.liveProgram {
        // As the system player's Info on iPad: the bar and the title give way to the
        // panel, the tabs stay above it (Sasha, 2026-12-02).
        tabs
        TVProgrammeInfoView(channel: channel, program: program, artworkWidth: 280,
                            summaryLineLimit: 5, large: true)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      } else {
        transport(channel)
        if manager.liveProgram != nil {
          tabs
        }
      }
    }
    .foregroundStyle(.primary)
    .animation(.smooth(duration: 0.3), value: chrome.infoOpen)
    // A channel change (or a guide that lost its programme) closes Info.
    .onChange(of: manager.liveProgram == nil) { _, none in
      if none { chrome.infoOpen = false }
    }
  }

  /// The logo, the channel, the programme, the buttons and the bar.
  @ViewBuilder
  private func transport(_ channel: TVChannel) -> some View {
    HStack(alignment: .bottom, spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        MacLiveChannelLogo(channel: channel)
          .frame(width: 96, height: 54)
        Text(channel.title)
          .font(.headline)
          .foregroundStyle(.secondary)
        Text(manager.liveProgram?.displayTitle ?? channel.title)
          .font(.title.bold())
          .lineLimit(2)
      }
      Spacer(minLength: 16)
      buttons
    }
    MacLiveTimeline(program: manager.liveProgram, next: manager.liveNextProgram,
                    player: manager.player)
  }

  /// The tab row under the bar — Info alone for now, as the system player's «Info».
  private var tabs: some View {
    HStack(spacing: 10) {
      tab("Info".localized, selected: chrome.infoOpen) { chrome.infoOpen.toggle() }
    }
  }

  @ViewBuilder
  private func tab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
    let label = Text(title)
      .font(.headline)
      .padding(.horizontal, 6)
    if selected {
      Button(action: action) { label.foregroundStyle(.black) }
        .buttonStyle(.glassProminent)
        .tint(.white)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    } else {
      Button(action: action) { label }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }
  }

  private var buttons: some View {
    HStack(spacing: 10) {
      Button {
        manager.isPlaying ? manager.player.pause() : manager.player.play()
      } label: {
        Image(systemName: manager.isPlaying ? "pause.fill" : "play.fill")
          .font(.title2)
          .frame(width: 28, height: 28)
      }
      .help(manager.isPlaying ? "Pause" : "Play")
      MacLiveVolume(player: manager.player)
      MacRoutePicker(player: manager.player)
        .frame(width: 28, height: 28)
        .padding(6)
        .glassEffect(.regular, in: .circle)
        .help("AirPlay")
    }
    .buttonStyle(.glass)
    .buttonBorderShape(.circle)
    .controlSize(.large)
  }
}

/// The bar: the programme from its start to its end, filled to where the picture is (the
/// stream's own clock when it carries one, else now), LIVE under that point, and what is
/// on next at the end. No programme known: LIVE alone.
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
          liveMark(at: at)
          Spacer(minLength: 0)
        }
      }
      .font(.callout.weight(.medium))
      .padding(.horizontal, 18)
      .padding(.vertical, 10)
      .glassEffect(.regular, in: .capsule)
      // LIVE sits under the bar's fill point, read from the bar itself (`FillPoint`).
      .overlayPreferenceValue(FillPoint.self) { anchor in
        if program != nil, let anchor {
          GeometryReader { proxy in
            liveMark(at: at)
              .fixedSize()
              .position(x: min(max(proxy[anchor].x, 60), proxy.size.width - 60),
                        y: proxy.size.height + 14)
          }
        }
      }
      .padding(.bottom, program == nil ? 0 : 22)
    }
  }

  private func bar(fraction: Double) -> some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.25))
        Capsule().fill(.white).frame(width: max(6, proxy.size.width * fraction))
          .anchorPreference(key: FillPoint.self, value: .trailing) { $0 }
      }
      .frame(height: 6)
      .frame(maxHeight: .infinity)
    }
    .frame(height: 16)
    .accessibilityElement()
    .accessibilityLabel("Programme progress")
    .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
  }

  private func liveMark(at date: Date) -> some View {
    HStack(spacing: 5) {
      Circle().fill(.red).frame(width: 8, height: 8)
      Text("LIVE").foregroundStyle(.red)
      Text(date.formatted(date: .omitted, time: .shortened)).monospacedDigit()
    }
    .font(.caption.weight(.semibold))
  }

  private func fraction(of program: EPGProgram, at date: Date) -> Double {
    let length = program.stop.timeIntervalSince(program.start)
    guard length > 0 else { return 1 }
    return min(max(date.timeIntervalSince(program.start) / length, 0), 1)
  }

  /// Where the bar's fill ends, for the LIVE mark under it.
  private struct FillPoint: PreferenceKey {
    static let defaultValue: Anchor<CGPoint>? = nil
    static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) {
      value = value ?? nextValue()
    }
  }

  private func endLabel(_ program: EPGProgram) -> String {
    let end = program.stop.formatted(date: .omitted, time: .shortened)
    guard let next, abs(next.start.timeIntervalSince(program.stop)) < 60 else { return end }
    return "\(end) – \(next.displayTitle)"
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
