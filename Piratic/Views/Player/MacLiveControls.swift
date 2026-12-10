//
//  MacLiveControls.swift
//  Piratic
//
//  The Mac's own controls for a live channel (`FeatureFlags.macLiveControls`). AVKit on
//  macOS has no way to be told what a channel is showing: `AVPlayerView` takes no
//  `externalMetadata` and no programme dates (tvOS's `AVKitMetadataIdentifierExactStartDate`
//  is tvOS-only), so its bar is the stream's seekable window and its title is empty. A
//  channel therefore plays with `controlsStyle = .none` and these over the picture.
//
//  Laid out as the system player on macOS 26 (Sasha, 2026-12-02, «делаем эпл же»):
//  Picture in Picture and AirPlay in a capsule at the top left, volume at the top right,
//  −10 / play-pause / +10 in the middle, the channel and programme over a bar in a glass
//  capsule at the bottom, and subtitles, audio and the guide in one capsule to its right.
//  Films and series keep AVKit's controls.
//

#if os(macOS)
import AppKit
import AVKit
import Combine
import SwiftUI
import KinoPubBackend
import PiraticUI

/// When the live controls show: on pointer movement over the player or any key, for a
/// few seconds, and for as long as the pointer rests on them or playback is paused —
/// AVKit's own rule. The window's title bar follows this, as it follows AVKit's panel for
/// a film (`MacPlayerWindowChrome`). The keyboard is the system player's
/// (`handleKey`).
@MainActor
final class MacLiveChrome: NSObject, ObservableObject {
  /// The live controls are the player's controls now (a channel, flag on).
  @Published var active = false {
    // Live → film → live in one window: no panel or hold carried over, so the first Esc
    // is not eaten by a panel that is no longer there.
    didSet {
      if !active, oldValue { reset() }
    }
  }
  @Published private(set) var visible = true
  /// The window is in full screen: no title bar over the top row, which moves up.
  @Published private(set) var isFullScreen = false

  /// The pointer is over the controls themselves: they stay.
  var pointerOnControls = false {
    didSet { pointerOnControls ? show() : scheduleHide() }
  }
  var isPaused = false {
    didSet { isPaused ? show() : scheduleHide() }
  }
  /// A control is being worked (the volume slider dragged): a finger has no hover to
  /// hold the controls with, so the control holds them itself until it lets go.
  var controlInUse = false {
    didSet { controlInUse ? show() : scheduleHide() }
  }
  /// The controls came up for a finger's tap on the picture (macOS 27, a touch display or
  /// a Sidecar iPad): what opens only under the pointer (the volume slider) opens with
  /// them, as HIG asks for hidden controls on a touch Mac. The pointer's next move ends it.
  @Published private(set) var shownByTouch = false
  /// A panel or popover is open (Info, the guide): the controls stay until it closes
  /// (Esc, or its button again).
  @Published var panelOpen = false {
    didSet { panelOpen ? show() : scheduleHide() }
  }

  /// The channel's player, for the keyboard.
  weak var player: AVPlayer?

  /// Nothing may hide the controls now. Hover and pause hold them only while the pointer
  /// is over the picture: with it gone from the window they leave as Apple's player's
  /// do, paused or not. SwiftUI's `onHover` often never reports the exit when the
  /// pointer leaves the window fast across the bar (Sasha, 2026-12-03: controls stayed
  /// up for good), so the pointer is read where it is, not from that flag.
  /// An open panel or Customize Controls… holds them anywhere.
  private var held: Bool {
    panelOpen || Self.tuningOpen || controlInUse || (pointerInView && (pointerOnControls || isPaused))
  }

  private var pointerInView: Bool {
    guard let view, let window = view.window, window.isVisible else { return false }
    let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
#if DEBUG
    if let pointerOverride { return frame.contains(pointerOverride) }
#endif
    return frame.contains(NSEvent.mouseLocation)
  }
#if DEBUG
  /// The key script's "exit": a pointer off the window, without moving the viewer's.
  private var pointerOverride: NSPoint?
#endif

  /// Player › Customize Controls… is open: every channel's controls stay while its
  /// sliders move, and leave as usual once it closes.
  private(set) static var tuningOpen = false
  private static let tuningChanged = Notification.Name("MacLiveChrome.tuningChanged")

  static func setTuningOpen(_ open: Bool) {
    guard tuningOpen != open else { return }
    tuningOpen = open
    NotificationCenter.default.post(name: tuningChanged, object: nil)
  }

  static let hideDelay: TimeInterval = 3

  private weak var view: AVPlayerView?
  private var trackingArea: NSTrackingArea?
  private var touchTap: NSClickGestureRecognizer?
  private var hideTimer: Timer?
  private var keyMonitor: Any?
  private var fullScreenObservers: [NSObjectProtocol] = []

  func attach(to view: AVPlayerView) {
    guard self.view !== view else { return }
    detach()
    self.view = view
    let area = NSTrackingArea(rect: .zero,
                              options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                              owner: self, userInfo: nil)
    view.addTrackingArea(area)
    trackingArea = area
    if #available(macOS 27.0, *) {
      // A finger has no hover to bring the controls up: its tap on the picture does.
      // Touch only (`buttonMask = 0`), so a click still reaches AVKit and the window's
      // double-click as before; never hides on a tap, as a tap on a control under the
      // finger would otherwise take the controls away with it.
      let tap = NSClickGestureRecognizer(target: self, action: #selector(touchTapped(_:)))
      tap.buttonMask = 0
      tap.allowedTouchTypes = .direct
      tap.delaysPrimaryMouseButtonEvents = false
      tap.delegate = self
      view.addGestureRecognizer(tap)
      touchTap = tap
    }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let windowNumber = event.windowNumber
      let handled = MainActor.assumeIsolated { () -> Bool in
        guard let self, self.active, let window = self.view?.window,
              window.windowNumber == windowNumber,
              !(window.firstResponder is NSText) else { return false }
        return self.handleKey(event, in: window)
      }
      return handled ? nil : event
    }
    fullScreenObservers.append(NotificationCenter.default.addObserver(
      forName: Self.tuningChanged, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          Self.tuningOpen ? self.show() : self.scheduleHide()
        }
      })
    for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
      fullScreenObservers.append(NotificationCenter.default.addObserver(
        forName: name, object: nil, queue: .main) { [weak self] note in
          let window = note.object as? NSWindow
          MainActor.assumeIsolated {
            guard let self, let window, window === self.view?.window else { return }
            self.isFullScreen = window.styleMask.contains(.fullScreen)
          }
        })
    }
#if DEBUG
    // `-PIRATICLivePanel info|guide`: that panel opens with the player, for screenshots.
    if UserDefaults.standard.string(forKey: "PIRATICLivePanel") != nil { panelOpen = true }
    runKeyScript()
#endif
    show()
  }

#if DEBUG
  /// `-PIRATICLiveKeyScript "space,left,up,m,f"`: posts those keys to the player window
  /// through the app's own event queue (no HID, the pointer and keyboard stay the
  /// viewer's) and writes what each did to stderr — every key checked on a real channel.
  private func runKeyScript() {
    guard let script = UserDefaults.standard.string(forKey: "PIRATICLiveKeyScript") else { return }
    let keys: [String: (UInt16, String, NSEvent.ModifierFlags)] = [
      "space": (49, " ", []), "k": (40, "k", []), "j": (38, "j", []), "l": (37, "l", []),
      "left": (123, String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.function, .numericPad]),
      "right": (124, String(UnicodeScalar(NSRightArrowFunctionKey)!), [.function, .numericPad]),
      "up": (126, String(UnicodeScalar(NSUpArrowFunctionKey)!), [.function, .numericPad]),
      "down": (125, String(UnicodeScalar(NSDownArrowFunctionKey)!), [.function, .numericPad]),
      "optleft": (123, String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.function, .numericPad, .option]),
      "optright": (124, String(UnicodeScalar(NSRightArrowFunctionKey)!), [.function, .numericPad, .option]),
      "m": (46, "m", []), "f": (3, "f", []), "esc": (53, "\u{1b}", []), "tab": (48, "\t", []),
    ]
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(8))
      for name in script.split(separator: ",").map(String.init) {
        // "hover": the pointer on the controls, as `onHover` reports it; "exit": the
        // tracking area's exit with the pointer taken off the window (the viewer's own
        // pointer stays where it is), to check nothing pins the controls after it.
        if name == "hover" || name == "exit" {
          guard let self else { continue }
          if name == "hover" {
            self.pointerOverride = nil
            self.pointerOnControls = true
          } else {
            let frame = self.view?.window?.frame ?? .zero
            self.pointerOverride = NSPoint(x: frame.minX - 40, y: frame.minY - 40)
            if let event = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: self.view?.window?.windowNumber ?? 0,
                                                  context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) {
              self.mouseExited(with: event)
            }
          }
          self.logState("after \(name) inView=\(self.pointerInView)")
          continue
        }
        // "wait": five idle seconds, to see whether the controls hid.
        if name == "wait" {
          try? await Task.sleep(for: .seconds(5))
          self?.logState("after wait")
          continue
        }
        guard let self, let window = self.view?.window, let (code, chars, flags) = keys[name] else { continue }
        self.logState("before \(name)")
        for type in [NSEvent.EventType.keyDown, .keyUp] {
          if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil,
                                          characters: chars, charactersIgnoringModifiers: chars,
                                          isARepeat: false, keyCode: code) {
            NSApp.sendEvent(event)
          }
        }
        try? await Task.sleep(for: .seconds(name == "f" ? 3 : 1.5))
        self.logState("after \(name)")
      }
    }
  }

  private func logState(_ tag: String) {
    guard let player, let item = player.currentItem else { return }
    let behind = MacLivePlayback.behindLive(player).map { String(format: "%.1f", $0) } ?? "-"
    let line = "KEYTEST \(tag): rate=\(player.rate) behind=\(behind) vol=\(player.volume) "
      + "canForward=\(MacLivePlayback.canSkipForward(player)) muted=\(player.isMuted) fullScreen=\(isFullScreen)/\(view?.window?.styleMask.contains(.fullScreen) == true) key=\(view?.window?.isKeyWindow == true) active=\(NSApp.isActive) behavior=\(view?.window?.collectionBehavior.rawValue ?? 0) mask=\(view?.window?.styleMask.rawValue ?? 0) panel=\(panelOpen) visible=\(visible) responder=\(view?.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "-") "
      + "t=\(String(format: "%.1f", item.currentTime().seconds))\n"
    FileHandle.standardError.write(Data(line.utf8))
  }
#endif

  func detach() {
    if let trackingArea { view?.removeTrackingArea(trackingArea) }
    trackingArea = nil
    if let touchTap { touchTap.view?.removeGestureRecognizer(touchTap) }
    touchTap = nil
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    keyMonitor = nil
    fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
    fullScreenObservers = []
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

  // MARK: Keyboard

  /// The system player's keys, measured on `AVPlayerView` on macOS 27.3 (2026-12-02) and
  /// bent where a channel needs it: Space plays and pauses; ↑ / ↓ step the volume by
  /// 1/16; ⌥← / ⌥→ go to the start / end. AVKit's ← / → step a frame and pause, which on
  /// a channel is a stall, so they skip 10 seconds as the buttons do (TV app, iPad); J / L
  /// the same, K plays and pauses. M mutes and F toggles full screen, as in TV and QuickTime.
  /// Esc closes an open panel first; with none, it is the window's (full screen). Any
  /// other key shows the controls and goes on its way (Tab still walks the buttons).
  private func handleKey(_ event: NSEvent, in window: NSWindow) -> Bool {
    let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
    show()
    guard mods.isEmpty || mods == .option, let player else { return false }
    let option = mods == .option
    switch (event.keyCode, option) {
    case (49, false) where focusIsOnControls(in: window):
      // Keyboard navigation on and a button of ours focused (Tab): Space presses it, as
      // anywhere in macOS (CodeRabbit on #321). K still plays and pauses.
      return false
    case (49, false), (40, false): // Space, K
      MacLivePlayback.togglePlayback(player)
    case (123, false), (38, false): // ←, J
      MacLivePlayback.skip(player, by: -MacLivePlayback.skipInterval)
    case (124, false), (37, false): // →, L
      MacLivePlayback.skip(player, by: MacLivePlayback.skipInterval)
    case (123, true): // ⌥←: as far back as the stream keeps
      MacLivePlayback.seekToStart(player)
    case (124, true): // ⌥→: live
      MacLivePlayback.goLive(player)
    case (126, false): // ↑
      MacLivePlayback.stepVolume(player, by: 1)
    case (125, false): // ↓
      MacLivePlayback.stepVolume(player, by: -1)
    case (46, false): // M
      player.isMuted.toggle()
    case (3, false): // F
      window.toggleFullScreen(nil)
    case (53, false): // Esc closes Info first; with it closed, Esc is the window's.
      guard panelOpen else { return false }
      panelOpen = false
    default:
      return false
    }
    return true
  }

  /// A control is focused: the system's keyboard navigation is on and the window's first
  /// responder is not the player view (where it sits until Tab moves it). Measured
  /// 2026-12-02 with keyboard navigation off: Tab leaves it on AVKit's content view.
  private func focusIsOnControls(in window: NSWindow) -> Bool {
    guard NSApp.isFullKeyboardAccessEnabled, let view,
          let responder = window.firstResponder as? NSView else { return false }
    return !(responder === view || responder.isDescendant(of: view))
  }

  // MARK: Window

  /// The player view moved into a window (or out): the full-screen state follows it.
  /// Called from `viewDidMoveToWindow`, which SwiftUI runs inside its own view update:
  /// `@Published` announces every assignment, equal or not, so only a real change is
  /// written (an unchanged value published there was Xcode's "Publishing changes from
  /// within view updates"). Entering and leaving full screen later arrive through the
  /// window's notifications, outside any update.
  func windowChanged() {
    guard let window = view?.window else { return }
    let fullScreen = window.styleMask.contains(.fullScreen)
    if isFullScreen != fullScreen { isFullScreen = fullScreen }
  }

  /// AVKit's own Picture in Picture, as its button in the film controls starts it: the
  /// `AVPlayerView` delegate hooks (`MacVideoPlayer.Coordinator`) then step the window
  /// aside and back exactly as for a film. Apple API limitation: `AVPlayerView` has no
  /// public call to start it, only its button, which `controlsStyle = .none` hides.
  var canPictureInPicture: Bool {
    view?.responds(to: Self.pictureInPictureAction) == true
  }

  func togglePictureInPicture() {
    guard let view, view.responds(to: Self.pictureInPictureAction) else { return }
    view.perform(Self.pictureInPictureAction, with: nil)
  }

  private static let pictureInPictureAction = NSSelectorFromString("pictureInPictureButtonTapped:")

  func toggleFullScreen() {
    view?.window?.toggleFullScreen(nil)
  }

  // MARK: Showing and hiding

  // The tracking area's owner is an NSObject, not an NSResponder: without the explicit
  // names Swift exports `mouseMovedWith:` etc., and AppKit's `mouseMoved:` /
  // `mouseEntered:` / `mouseExited:` raised «unrecognized selector» on every pointer move
  // over every player window, film or channel.
  @objc(mouseMoved:) func mouseMoved(with event: NSEvent) {
    if shownByTouch { shownByTouch = false }
    show()
  }
  @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { show() }

  @objc private func touchTapped(_ recognizer: NSClickGestureRecognizer) {
    guard active, recognizer.state == .ended else { return }
    if !shownByTouch { shownByTouch = true }
    show()
  }
  @objc(mouseExited:) func mouseExited(with event: NSEvent) {
    // A hover the overlay never closed ends here.
    pointerOnControls = false
    hideTimer?.invalidate()
    guard !held else { return }
    hideTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.hide() }
    }
  }

  func show() {
    if let window = view?.window, isFullScreen != window.styleMask.contains(.fullScreen) {
      isFullScreen = window.styleMask.contains(.fullScreen)
    }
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
    if shownByTouch { shownByTouch = false }
    // As AVKit does over a playing film: the pointer leaves with the controls — only
    // when it is over the picture, never over another window.
    if pointerInView { NSCursor.setHiddenUntilMouseMoves(true) }
  }
}

/// How the live controls show what else the channel has — a choice in View › Live
/// Channel Controls, so the three can be compared on real channels (Sasha, 2026-12-02).
/// The transport is the same in all three.
enum MacLiveControlsStyle: String, CaseIterable, Identifiable {
  /// UHF's: the programme's description right over the bar; the guide from its button.
  case uhf
  /// The Mac player's: Info and the guide as popovers from their buttons, as AVKit's
  /// chapter list.
  case mac
  /// The iPad player's: Info / TV Guide tabs under the bar; a tab swaps the bar for its panel.
  case ipad

  static let storageKey = "macLiveControlsStyle"
  static let standard = MacLiveControlsStyle.uhf
  /// View › Live Channel Controls › Split Bar by Programme: the bar ends with the
  /// programme and the next one gets a short stretch of its own, as UHF draws it. Off by
  /// default — the system player has one bar (Sasha, 2026-12-02).
  static let splitBarKey = "macLiveSplitBar"
  /// Player › Backing Under Time: the bar's times in a glass capsule. Off by default —
  /// the system player sets them straight on the picture (Sasha, 2026-12-02).
  static let timeBackingKey = "macLiveTimeBacking"
  /// Player › Channel Logo: the channel's logo on its plate before the channel line. Off
  /// by default — the line names the channel, as the system player's names the show
  /// (Sasha, 2026-12-03: an option, not gone).
  static let channelLogoKey = "macLiveChannelLogo"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .uhf: "Live_Style_UHF".localized
    case .mac: "Live_Style_Mac".localized
    case .ipad: "Live_Style_iPad".localized
    }
  }
}

/// Where «О передаче» opens from — Player › Info.
enum MacLiveInfoStyle: String, CaseIterable, Identifiable {
  /// The system player's: a chevron after the programme's name; a click unfolds the
  /// description above the bar, pushing the controls up.
  case chevron
  /// A button in the capsule by the bar, with a popover.
  case popover

  static let storageKey = "macLiveInfoStyle"
  static let standard = MacLiveInfoStyle.chevron

  var id: String { rawValue }

  var title: String {
    switch self {
    case .chevron: "Info_Style_Chevron".localized
    case .popover: "Info_Style_Popover".localized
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
  @AppStorage(MacLiveControlsStyle.splitBarKey) private var splitBar = false
  @AppStorage(MacLiveControlsStyle.timeBackingKey) private var timeBacking = false
  @AppStorage(MacLiveControlsStyle.channelLogoKey) private var channelLogo = false
  @AppStorage(MacLiveInfoStyle.storageKey) private var infoStyle = MacLiveInfoStyle.standard
#if DEBUG
  @Environment(\.openWindow) private var openWindow
#endif
  @LiveTuned(.iconSize) private var iconSize
  @LiveTuned(.iconSide) private var iconSide
  @LiveTuned(.barHeight) private var barHeight
  @LiveTuned(.topCapsuleHeight) private var topCapsuleHeight
  @LiveTuned(.topScrimHeight) private var topScrimHeight
  @LiveTuned(.topScrimOpacity) private var topScrimOpacity
  @LiveTuned(.bottomScrimOpacity) private var bottomScrimOpacity
  @LiveTuned(.pictureDim) private var pictureDim

  /// The open panel (iPad tabs) or popover (Mac buttons).
  @State private var panel: LivePanel?
  /// The tab drawn selected. It turns white a beat before the panel moves, outside the
  /// layout animation — as on iPad — so the fill never crossfades through grey.
  @State private var highlighted: LivePanel?

  var body: some View {
    if chrome.active, let channel = manager.playItem as? TVChannel {
      ZStack {
        // The picture dims a touch (tunable, off by default) and darkens towards the top
        // and bottom edges, under the capsules, so white glyphs read on any frame.
        Color.black.opacity(pictureDim)
          .allowsHitTesting(false)
        VStack {
          LinearGradient(colors: [.black.opacity(topScrimOpacity), .clear],
                         startPoint: .top, endPoint: .bottom)
            .frame(height: topScrimHeight)
          Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
        VStack(spacing: 0) {
          topRow
          Spacer(minLength: 0)
          content(channel)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
            .padding(.top, 120)
            .background(alignment: .bottom) {
              // Deeper under a panel: its text runs over the picture.
              LinearGradient(stops: [.init(color: .clear, location: 0),
                                     .init(color: .black.opacity(panelShown ? max(0.7, bottomScrimOpacity) : bottomScrimOpacity * 0.6),
                                           location: 0.45),
                                     .init(color: .black.opacity(panelShown ? max(0.9, bottomScrimOpacity) : bottomScrimOpacity),
                                           location: 1)],
                             startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            }
            .onHover { chrome.pointerOnControls = $0 }
        }
        // The transport in the middle of the picture, as the system player's.
        if !panelShown {
          MacLiveTransport(manager: manager)
            .onHover { chrome.pointerOnControls = $0 }
            .transition(.opacity)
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
        await TVProgrammeArtwork.warm(warmProgrammes(manager.liveSchedule, now: .now))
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
        // `-PIRATICOpenLiveTuning YES`: Player › Customize Controls… with the channel.
        if UserDefaults.standard.bool(forKey: "PIRATICOpenLiveTuning") {
          openWindow(id: MacLiveTuningView.windowID)
        }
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

  /// The chevron's Info, unfolded above the bar (not the iPad style's tab panel).
  private var inlineInfoShown: Bool {
    style != .ipad && infoStyle == .chevron && panel == .info
  }

  /// What the guide says the programme is about, its picture to the right: the title and
  /// badge are already in the lines above. A few lines in the body's size, smaller than
  /// the title page's description (Sasha, 2026-12-02).
  private func inlineInfo(_ channel: TVChannel, _ program: EPGProgram) -> some View {
    HStack(alignment: .top, spacing: 16) {
      if let summary = program.summary {
        Text(summary)
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(3)
          .frame(maxWidth: 560, alignment: .leading)
          .textSelection(.enabled)
      }
      TVProgrammeArtwork(channel: channel, program: program)
        .frame(width: 160)
    }
  }

  private func toggleInfo() {
    let next: LivePanel? = panel == .info ? nil : .info
    if style == .ipad {
      // As the tab: the pill turns white first, then the stack moves.
      highlighted = next
      Task { @MainActor in panel = next }
    } else {
      panel = next
    }
  }

  /// Picture in Picture and AirPlay at the top left, under the window's buttons; the
  /// volume at the top right — the system player's top row.
  private var topRow: some View {
    HStack(alignment: .top) {
      HStack(spacing: 0) {
        if chrome.canPictureInPicture {
          Button {
            chrome.togglePictureInPicture()
          } label: {
            Image(systemName: "pip.enter")
              .frame(width: iconSide, height: iconSide)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help("Picture in Picture".localized)
          .accessibilityLabel("Picture in Picture".localized)
        }
        MacRoutePicker(player: manager.player)
          .frame(width: iconSide, height: iconSide)
          .help("AirPlay")
      }
      .modifier(LiveButtonCapsule())
      Spacer(minLength: 16)
      MacLiveVolume(player: manager.player, chrome: chrome)
    }
    .padding(.horizontal, 20)
    // Under the title bar's traffic lights in a window; at the top edge in full screen.
    .padding(.top, chrome.isFullScreen ? 20 : 40)
    .onHover { chrome.pointerOnControls = $0 }
    .opacity(panelShown ? 0 : 1)
    .animation(.smooth(duration: 0.3), value: panelShown)
  }

  @ViewBuilder
  private func content(_ channel: TVChannel) -> some View {
    // One stack, pinned to the bottom. Opening a tab adds its panel under the tabs, so
    // everything above is pushed up by the panel's height while the title, buttons and
    // bar fade out on the way — the system player's Info on iPad, frame by frame from
    // Sasha's recording (2026-12-02): the pill turns white, then within ~0.3 s the
    // whole stack rises with the panel coming up from under the edge.
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 14) {
        header(channel)
        // The chevron's «О передаче»: unfolds above the bar, the title and channel line
        // rising with it — the iPad player's Info, in place.
        if inlineInfoShown, let program = manager.liveProgram {
          inlineInfo(channel, program)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        HStack(spacing: 12) {
          MacLiveTimeline(program: manager.liveProgram, next: manager.liveNextProgram,
                          player: manager.player, split: splitBar, backing: timeBacking)
          buttons(channel)
        }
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

  /// The channel with «Прямой эфир», the programme — and under UHF with the Info popover,
  /// what it is about. No hours: the bar has them (Sasha, 2026-12-02). The logo only with
  /// Player › Channel Logo: otherwise the line names the channel, as the system player's
  /// names the show.
  private func header(_ channel: TVChannel) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        if channelLogo {
          // Its identity is the channel's: a new programme changes the text beside it,
          // never this view, so the logo neither reloads nor fades.
          MacLiveChannelLogo(channel: channel)
            .id(channel.id)
        }
        Text(channel.title)
        // «Прямой эфир» is about the programme, so it sits with it, never on the bar.
        if manager.liveProgram?.isLiveBroadcast == true {
          TVLiveBadge()
        }
      }
      .font(.headline)
      .foregroundStyle(.secondary)
      programmeTitle(channel)
      // The chevron's whole point is to show this on demand: with it, nothing until then.
      if style == .uhf, infoStyle == .popover, let summary = manager.liveProgram?.summary {
        Text(summary)
          .font(.title3)
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .frame(maxWidth: 760, alignment: .leading)
          .padding(.top, 2)
      }
    }
  }

  /// The programme's name; with the chevron Info, a button that unfolds «О передаче» —
  /// the system player's title with its chevron (Sasha, 2026-12-02).
  @ViewBuilder
  private func programmeTitle(_ channel: TVChannel) -> some View {
    // One line: the chevron then sits right after its last word (or the ellipsis), never
    // out at the end of a wrapped line.
    let name = Text(manager.liveProgram?.displayTitle ?? channel.title)
      .font(.title.bold())
      .lineLimit(1)
    if infoStyle == .chevron, manager.liveProgram != nil {
      let open = panel == .info
      Button(action: toggleInfo) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          name
          Image(systemName: "chevron.right")
            .font(.title2.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(open ? 90 : 0))
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("About the Programme".localized)
      .accessibilityHint("About the Programme".localized)
      .accessibilityAddTraits(open ? .isSelected : [])
    } else {
      name
    }
  }

  /// The capsule to the right of the bar: subtitles and audio, then the guide (and Info
  /// in the Mac style) — the system player's, where it keeps its subtitle and audio menus.
  private func buttons(_ channel: TVChannel) -> some View {
    HStack(spacing: 0) {
      MacLiveMediaMenus(item: manager.player.currentItem)
      if style != .ipad {
        if FeatureFlags.playerSidebar {
          // The window's list on its programme tab: one list button, not a popover beside
          // the sidebar (Sasha, 2026-12-02: «зачем две кнопки очереди»).
          Button {
            PlayerSidebarPreferences.toggleProgramme()
          } label: {
            Image(systemName: "list.bullet")
              .frame(width: iconSide, height: iconSide)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help("TV Guide".localized)
          .accessibilityLabel("TV Guide".localized)
        } else {
          capsuleButton(.guide, symbol: "list.bullet", help: "TV Guide".localized) {
            LiveGuideList(channel: channel, schedule: manager.liveSchedule)
          }
        }
        if infoStyle == .popover, let program = manager.liveProgram {
          capsuleButton(.info, symbol: "info.circle", help: "Info".localized) {
            TVProgrammeInfoView(channel: channel, program: program, artworkWidth: 220)
              .padding(16)
              .frame(width: 560)
          }
        }
      }
    }
    // The same capsule as Picture in Picture and AirPlay at the top (Sasha, 2026-12-02).
    .modifier(LiveButtonCapsule())
  }

  /// A plain icon in the right capsule that opens its popover above itself.
  private func capsuleButton<Content: View>(_ which: LivePanel, symbol: String, help: String,
                                            @ViewBuilder popover: @escaping () -> Content) -> some View {
    Button {
      panel = panel == which ? nil : which
    } label: {
      Image(systemName: symbol)
        .frame(width: iconSide, height: iconSide)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel(help)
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
    .liveGlass(in: Capsule())
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// The numbers the live controls are drawn with, tunable live from Player › Customize
/// Controls… (`MacLiveTuningView`) over a playing channel (Sasha, 2026-12-02: «я
/// понастраиваю сам»). Defaults: the system player on macOS 26 for the centre (about
/// 90 / 60 pt on Sasha's screenshot of it), 17 pt symbols in 32 pt hit areas and a 44 pt
/// bar for the capsules; the over-video glass recipe — clear glass on a 0.3 black with a
/// 0.2 white 1 pt rim — and a 0.6 scrim at the top and bottom edges, as the macOS 26
/// players in Sasha's GitHub folder have them (Parallax, Lumen).
enum MacLiveTuning: String, CaseIterable, Identifiable {
  case playSize, skipSize, centerIconScale, centerSpacing
  case iconSize, iconSide, barHeight, topCapsuleHeight
  case knob, trackHeight
  case glassDim, hairline, hairlineWidth
  case topScrimHeight, topScrimOpacity, bottomScrimOpacity, pictureDim

  var id: String { rawValue }
  var key: String { "macLiveTuning.\(rawValue)" }

  var standard: Double {
    switch self {
    case .playSize: 90
    case .skipSize: 60
    case .centerIconScale: 0.42
    case .centerSpacing: 36
    case .iconSize: 17
    case .iconSide: 32
    case .barHeight: 44
    case .topCapsuleHeight: 40
    case .knob: 15
    case .trackHeight: 5
    case .glassDim: 0.3
    case .hairline: 0.2
    case .hairlineWidth: 1
    case .topScrimHeight: 130
    case .topScrimOpacity: 0.6
    case .bottomScrimOpacity: 0.6
    case .pictureDim: 0
    }
  }

  var range: ClosedRange<Double> {
    switch self {
    case .playSize: 40...160
    case .skipSize: 28...120
    case .centerIconScale: 0.25...0.7
    case .centerSpacing: 0...120
    case .iconSize: 11...30
    case .iconSide: 20...56
    case .barHeight: 28...72
    case .topCapsuleHeight: 24...64
    case .knob: 0...28
    case .trackHeight: 2...12
    case .glassDim, .hairline: 0...1
    case .hairlineWidth: 0...4
    case .topScrimHeight: 0...400
    case .topScrimOpacity, .bottomScrimOpacity: 0...1
    case .pictureDim: 0...0.6
    }
  }

  /// Points step by whole points (half for thin lines); opacities and ratios by 0.01.
  var step: Double {
    switch self {
    case .centerIconScale, .glassDim, .hairline, .topScrimOpacity, .bottomScrimOpacity, .pictureDim: 0.01
    case .hairlineWidth, .trackHeight: 0.5
    default: 1
    }
  }

  var isFraction: Bool { step < 0.5 }

  var title: String {
    switch self {
    case .playSize: "Play button"
    case .skipSize: "Skip buttons"
    case .centerIconScale: "Centre symbol scale"
    case .centerSpacing: "Centre spacing"
    case .iconSize: "Capsule symbols"
    case .iconSide: "Capsule button"
    case .barHeight: "Bar height"
    case .topCapsuleHeight: "Top capsules height"
    case .knob: "Knob"
    case .trackHeight: "Track"
    case .glassDim: "Glass dim"
    case .hairline: "Rim opacity"
    case .hairlineWidth: "Rim width"
    case .topScrimHeight: "Top scrim height"
    case .topScrimOpacity: "Top scrim"
    case .bottomScrimOpacity: "Bottom scrim"
    case .pictureDim: "Whole picture dim"
    }
  }

  /// The group in the tuning window.
  var group: String {
    switch self {
    case .playSize, .skipSize, .centerIconScale, .centerSpacing: "Centre"
    case .iconSize, .iconSide, .barHeight, .topCapsuleHeight, .knob, .trackHeight: "Capsules and bar"
    case .glassDim, .hairline, .hairlineWidth: "Glass"
    case .topScrimHeight, .topScrimOpacity, .bottomScrimOpacity, .pictureDim: "Scrims"
    }
  }

  static func reset() {
    allCases.forEach { UserDefaults.standard.removeObject(forKey: $0.key) }
  }
}

/// One tuned number, read live: a view that declares it redraws when the slider moves.
@propertyWrapper
struct LiveTuned: DynamicProperty {
  @AppStorage private var value: Double

  init(_ tuning: MacLiveTuning) {
    _value = AppStorage(wrappedValue: tuning.standard, tuning.key)
  }

  var wrappedValue: Double { value }
}

/// The over-video glass of every live capsule and button, with the tuned dim and rim.
private struct MacLiveGlass<S: InsettableShape>: ViewModifier {
  let shape: S
  var interactive = false
  @LiveTuned(.glassDim) private var dim
  @LiveTuned(.hairline) private var hairline
  @LiveTuned(.hairlineWidth) private var hairlineWidth

  func body(content: Content) -> some View {
    content.piraticVideoControlGlass(in: shape, dim: dim, hairline: hairline,
                                     hairlineWidth: hairlineWidth, interactive: interactive)
  }
}

/// One capsule for every row of buttons — Picture in Picture and AirPlay at the top, the
/// subtitles, audio and guide by the bar, the volume: the same height, symbol size, button
/// size and inset (Sasha, 2026-12-02: the bar's had a fixed width and looked padded).
private struct LiveButtonCapsule: ViewModifier {
  @LiveTuned(.iconSize) private var iconSize
  @LiveTuned(.iconSide) private var iconSide
  @LiveTuned(.topCapsuleHeight) private var height

  func body(content: Content) -> some View {
    content
      .font(.system(size: iconSize, weight: .medium))
      .environment(\.liveToolSide, iconSide)
      .padding(.horizontal, (height - iconSide) / 2)
      .frame(height: height)
      .liveGlass(in: Capsule())
  }
}

private struct LiveToolSideKey: EnvironmentKey {
  static let defaultValue: CGFloat = 28
}

private extension EnvironmentValues {
  /// The hit area of a button in the capsule by the bar.
  var liveToolSide: CGFloat {
    get { self[LiveToolSideKey.self] }
    set { self[LiveToolSideKey.self] = newValue }
  }
}

private extension View {
  func liveGlass(in shape: some InsettableShape, interactive: Bool = false) -> some View {
    modifier(MacLiveGlass(shape: shape, interactive: interactive))
  }
}

/// −10, play / pause, +10 in the middle of the picture, as the system player's. +10 is
/// off at the live edge: there is nothing later to go to.
private struct MacLiveTransport: View {
  @ObservedObject var manager: PlayerManager
  @LiveTuned(.playSize) private var playSize
  @LiveTuned(.skipSize) private var skipSize
  @LiveTuned(.centerIconScale) private var iconScale
  @LiveTuned(.centerSpacing) private var spacing

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { _ in
      let player = manager.player
      HStack(spacing: spacing) {
        skipButton(-1, enabled: MacLivePlayback.canSkipBack(player))
        let title = manager.isPlaying ? "Pause".localized : "Play".localized
        Button {
          MacLivePlayback.togglePlayback(player)
        } label: {
          Image(systemName: manager.isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: playSize * iconScale, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            // `play.fill` sits right of its box's centre; nudge it back onto the disc's.
            .offset(x: manager.isPlaying ? 0 : -playSize * iconScale * 0.05)
            .frame(width: playSize, height: playSize)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .liveGlass(in: Circle(), interactive: true)
        .help(title)
        .accessibilityLabel(title)
        skipButton(1, enabled: MacLivePlayback.canSkipForward(player))
      }
      .foregroundStyle(.white)
    }
  }

  private func skipButton(_ direction: Double, enabled: Bool) -> some View {
    let back = direction < 0
    let label = back ? "Skip Back 10 Seconds".localized : "Skip Forward 10 Seconds".localized
    return Button {
      MacLivePlayback.skip(manager.player, by: direction * MacLivePlayback.skipInterval)
    } label: {
      Image(systemName: back ? "gobackward.10" : "goforward.10")
        .font(.system(size: skipSize * iconScale * 1.1, weight: .semibold))
        .opacity(enabled ? 1 : 0.4)
        .frame(width: skipSize, height: skipSize)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .liveGlass(in: Circle(), interactive: true)
    .disabled(!enabled)
    .help(label)
    .accessibilityLabel(label)
  }
}

/// Today's programmes from the guide, with the one on air (and any later today).
private func todaysProgrammes(_ schedule: [EPGProgram], now: Date) -> [EPGProgram] {
  let calendar = Calendar.current
  return schedule
    .filter { calendar.isDateInToday($0.start) || $0.isLive(at: now) }
    .sorted { $0.start < $1.start }
}

/// The pictures worth decoding ahead: the one on now and the next few — what the guide's
/// row shows first and the list's one picture — not the whole day.
private func warmProgrammes(_ schedule: [EPGProgram], now: Date) -> [EPGProgram] {
  Array(todaysProgrammes(schedule, now: now).filter { $0.stop > now }.prefix(9))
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
        // Never «19:5 / 0»: the time keeps its one line, the title gives way.
        .lineLimit(1)
        .fixedSize()
        .frame(minWidth: 48, alignment: .leading)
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

/// Where a channel's picture is and where it can go: the stream's seekable window (the
/// DVR), read off `AVPlayerItem`, in its own time and in wall-clock dates for the bar.
@MainActor
enum MacLivePlayback {
  /// The skip of the middle buttons, ← / → and J / L.
  static let skipInterval: Double = 10
  /// How far under the seekable end still counts as live. Measured on a kino.pub channel
  /// (2026-12-02): AVPlayer already holds the seekable end at its own distance from live
  /// (18 s, three segments), and playing at the edge reads within a segment of it.
  static let liveTolerance: Double = 10

  static func seekable(_ player: AVPlayer) -> CMTimeRange? {
    guard let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue,
          range.start.isNumeric, range.end.isNumeric, range.duration.seconds > 0 else { return nil }
    return range
  }

  /// Seconds behind the live edge; nil with no seekable window.
  static func behindLive(_ player: AVPlayer) -> Double? {
    guard let range = seekable(player), let item = player.currentItem else { return nil }
    return max(range.end.seconds - item.currentTime().seconds, 0)
  }

  /// Playing, and at the edge: LIVE is red.
  static func isAtLiveEdge(_ player: AVPlayer) -> Bool {
    guard player.rate != 0 else { return false }
    return (behindLive(player) ?? 0) <= liveTolerance
  }

  static func canSkipForward(_ player: AVPlayer) -> Bool {
    (behindLive(player) ?? 0) > liveTolerance
  }

  static func canSkipBack(_ player: AVPlayer) -> Bool {
    guard let range = seekable(player), let item = player.currentItem else { return false }
    return item.currentTime().seconds - range.start.seconds > 1
  }

  static func togglePlayback(_ player: AVPlayer) {
    player.timeControlStatus == .paused ? player.play() : player.pause()
  }

  /// Within the seekable window; a step forward that reaches its end is going live. A
  /// step back only ever seeks back — at the edge too, where the picture may read past
  /// the seekable end (CodeRabbit on #321).
  static func skip(_ player: AVPlayer, by seconds: Double) {
    guard let range = seekable(player), let item = player.currentItem else { return }
    let target = item.currentTime().seconds + seconds
    if seconds > 0, target >= range.end.seconds - liveTolerance {
      goLive(player)
      return
    }
    let clamped = min(max(target, range.start.seconds), range.end.seconds)
    let time = CMTime(seconds: clamped, preferredTimescale: 600)
    let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
    player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance)
  }

  static func goLive(_ player: AVPlayer) {
    guard let range = seekable(player) else { return }
    // Playing again only once the picture is there: a seek cut short by another (a
    // second click, a drag) leaves the play to that one.
    player.seek(to: range.end, toleranceBefore: .positiveInfinity, toleranceAfter: .zero) { finished in
      guard finished else { return }
      Task { @MainActor in player.play() }
    }
  }

  static func seekToStart(_ player: AVPlayer) {
    guard let range = seekable(player) else { return }
    player.seek(to: range.start, toleranceBefore: .zero, toleranceAfter: .positiveInfinity)
  }

  /// The system player's step: 1/16 of the range a press.
  static func stepVolume(_ player: AVPlayer, by steps: Float) {
    player.volume = min(max(player.volume + steps / 16, 0), 1)
    if steps > 0, player.isMuted { player.isMuted = false }
  }

  /// The wall-clock moment on screen: the stream's own clock (`EXT-X-PROGRAM-DATE-TIME`)
  /// when it carries one, else now less how far behind live the picture is.
  static func pictureDate(_ player: AVPlayer, now: Date) -> Date {
    if let date = player.currentItem?.currentDate() { return date }
    return now.addingTimeInterval(-(behindLive(player) ?? 0))
  }

  /// The seekable window as dates, around `pictureDate`.
  static func window(_ player: AVPlayer, at picture: Date) -> ClosedRange<Date>? {
    guard let range = seekable(player), let item = player.currentItem else { return nil }
    let current = item.currentTime().seconds
    let start = picture.addingTimeInterval(range.start.seconds - current)
    let end = picture.addingTimeInterval(range.end.seconds - current)
    return start < end ? start...end : nil
  }

  static func seek(_ player: AVPlayer, to date: Date, from picture: Date) {
    skip(player, by: date.timeIntervalSince(picture))
  }
}

/// The bar, in a glass capsule as the system player's: the programme from its start to
/// its end, with a knob where the picture is that drags within what the stream keeps;
/// what is on next after its end time; LIVE at the right end, where a film shows its time
/// left — never riding along the bar (Sasha, 2026-12-02). No programme known: the bar is
/// the seekable window itself.
private struct MacLiveTimeline: View {
  let program: EPGProgram?
  let next: EPGProgram?
  let player: AVPlayer
  /// UHF's split: the next programme as a short stretch of its own after this one's.
  let split: Bool
  /// The times and bar in a glass capsule (Player › Backing Under Time), or straight on
  /// the picture with a soft shadow, as the system player.
  let backing: Bool

  @State private var width: CGFloat = 800
  @LiveTuned(.barHeight) private var barHeight

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let picture = MacLivePlayback.pictureDate(player, now: context.date)
      let window = MacLivePlayback.window(player, at: picture)
      HStack(spacing: 12) {
        if let program {
          Text(Self.time(program.start))
          MacLiveBar(span: program.start...program.stop, position: picture, seekable: window) {
            MacLivePlayback.seek(player, to: $0, from: picture)
          }
          Text(Self.time(program.stop))
          if let next, abs(next.start.timeIntervalSince(program.stop)) < 60 {
            nextProgramme(next)
          }
        } else if let window {
          MacLiveBar(span: window, position: picture, seekable: window) {
            MacLivePlayback.seek(player, to: $0, from: picture)
          }
        } else {
          Spacer(minLength: 0)
        }
        // Read here, every tick: the button alone, with the same player, is not re-run.
        MacLiveEdgeButton(player: player, atEdge: MacLivePlayback.isAtLiveEdge(player))
      }
      .monospacedDigit()
      .font(.callout.weight(.medium))
      .padding(.horizontal, backing ? 18 : 0)
      .frame(height: barHeight)
      .shadow(color: .black.opacity(backing ? 0 : 0.45), radius: 3, y: 1)
      .modifier(TimeBacking(on: backing))
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
  }

  /// One line, at most 30% of the bar: a long name is cut, never pushes the bar away.
  private func nextProgramme(_ next: EPGProgram) -> some View {
    HStack(spacing: 8) {
      if split {
        Capsule()
          .fill(.white.opacity(0.25))
          .frame(width: max(32, width * 0.08), height: 5)
      }
      Text(next.displayTitle)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .frame(maxWidth: width * 0.3, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .help(next.displayTitle)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text(verbatim: "\("Up Next".localized): \(next.displayTitle)"))
  }

  private static func time(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
  }
}

/// The bar's glass capsule, when Player › Backing Under Time is on.
private struct TimeBacking: ViewModifier {
  let on: Bool

  func body(content: Content) -> some View {
    if on {
      content.liveGlass(in: Capsule())
    } else {
      content
    }
  }
}

/// A span of time as a track with a knob: filled to `position`, the stretch the stream
/// keeps (`seekable`) a shade lighter, and a drag on it seeks — within that stretch only.
private struct MacLiveBar: View {
  let span: ClosedRange<Date>
  let position: Date
  let seekable: ClosedRange<Date>?
  let onSeek: (Date) -> Void

  /// The knob while dragged, and until the seek lands.
  @State private var dragged: Double?
  @State private var settle: Task<Void, Never>?

  @LiveTuned(.knob) private var knob
  @LiveTuned(.trackHeight) private var trackHeight

  var body: some View {
    let shown = dragged ?? fraction(position)
    let reach = reach
    GeometryReader { proxy in
      let width = proxy.size.width
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.2))
        if let reach {
          Capsule()
            .fill(.white.opacity(0.2))
            .frame(width: width * (reach.upperBound - reach.lowerBound))
            .offset(x: width * reach.lowerBound)
        }
        Capsule().fill(.white).frame(width: max(trackHeight, width * shown))
      }
      .frame(height: trackHeight)
      .overlay(alignment: .leading) {
        Circle()
          .fill(.white)
          .shadow(color: .black.opacity(0.3), radius: 2)
          .frame(width: knob, height: knob)
          .offset(x: width * shown - knob / 2)
          .opacity(knob > 0 ? 1 : 0)
      }
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0)
        .onChanged { value in
          guard let reach, width > 0 else { return }
          settle?.cancel()
          dragged = min(max(value.location.x / width, reach.lowerBound), reach.upperBound)
        }
        .onEnded { _ in
          guard let target = dragged else { return }
          onSeek(date(at: target))
          // The picture takes a moment to get there; the knob waits for it.
          settle = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { dragged = nil }
          }
        })
    }
    .frame(height: max(20, knob + 4))
    .accessibilityElement()
    .accessibilityLabel("Programme progress")
    .accessibilityValue(Text(shown, format: .percent.precision(.fractionLength(0))))
    .accessibilityAdjustableAction { direction in
      guard reach != nil else { return }
      let step = direction == .increment ? MacLivePlayback.skipInterval : -MacLivePlayback.skipInterval
      onSeek(position.addingTimeInterval(step))
    }
  }

  private var length: TimeInterval { span.upperBound.timeIntervalSince(span.lowerBound) }

  /// Where a drag may go: what the stream keeps, within this programme. None when the two
  /// do not meet — the guide already on the next programme while the picture is still on
  /// this one's last seconds — and then the bar does not scrub (CodeRabbit on #321).
  private var reach: ClosedRange<Double>? {
    guard let seekable else { return nil }
    let lower = max(seekable.lowerBound, span.lowerBound)
    let upper = min(seekable.upperBound, span.upperBound)
    guard lower < upper else { return nil }
    return fraction(lower)...fraction(upper)
  }

  private func fraction(_ date: Date) -> Double {
    guard length > 0 else { return 1 }
    return min(max(date.timeIntervalSince(span.lowerBound) / length, 0), 1)
  }

  private func date(at fraction: Double) -> Date {
    span.lowerBound.addingTimeInterval(length * fraction)
  }
}

/// LIVE: red while the picture is at the stream's live edge; grey once it has fallen
/// behind (paused, a skip back, a stall), and then a click jumps back to the edge — the
/// system player's live indicator. Re-read every second by the timeline around it.
private struct MacLiveEdgeButton: View {
  let player: AVPlayer
  let atEdge: Bool

  var body: some View {
    Button {
      MacLivePlayback.goLive(player)
    } label: {
      HStack(spacing: 5) {
        Circle().frame(width: 8, height: 8)
        // AVKit's own word: «Live» / «Прямая трансляция», in capitals as it draws it.
        Text("Live Edge".localized)
          .textCase(.uppercase)
      }
      .font(.caption.weight(.bold))
      .foregroundStyle(atEdge ? Color.red : Color.secondary)
      .padding(.horizontal, 6)
      .padding(.vertical, 4)
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .disabled(atEdge)
    .help(atEdge ? "" : "Go to Live".localized)
    .accessibilityLabel(atEdge ? "Live Edge".localized : "Go to Live".localized)
  }
}

/// The volume at the top right, as the Mac player's: a round speaker button that opens
/// into its slider under the pointer (and for a moment after ↑ / ↓), closed otherwise
/// (Sasha, 2026-12-02). The speaker mutes; the slider is the player's own volume, not
/// the system's.
private struct MacLiveVolume: View {
  let player: AVPlayer
  @ObservedObject var chrome: MacLiveChrome
  @LiveTuned(.iconSide) private var iconSide
  @State private var volume: Float = 1
  @State private var muted = false
  @State private var hovering = false
  @State private var dragging = false
  /// Open for a moment after the keyboard changed the volume, to show where it is.
  @State private var nudged = false
  @State private var nudgeEnd: Task<Void, Never>?

  private var open: Bool {
#if DEBUG
    // `-PIRATICLiveVolumeOpen YES`: the slider out, for screenshots with no pointer.
    if UserDefaults.standard.bool(forKey: "PIRATICLiveVolumeOpen") { return true }
#endif
    return hovering || dragging || nudged || chrome.shownByTouch
  }

  var body: some View {
    HStack(spacing: 6) {
      Button {
        player.isMuted.toggle()
      } label: {
        Image(systemName: symbol)
          .contentTransition(.symbolEffect(.replace))
          .frame(width: iconSide, height: iconSide)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(muted ? "Unmute".localized : "Mute".localized)
      .accessibilityLabel(muted ? "Unmute".localized : "Mute".localized)
      if open {
        Slider(value: Binding(get: { muted ? 0 : volume }, set: { value in
          volume = value
          player.volume = value
          if value > 0, player.isMuted { player.isMuted = false }
        }), in: 0...1, onEditingChanged: { editing in
          dragging = editing
          chrome.controlInUse = editing
        })
          .frame(width: 96)
          .controlSize(.small)
          .tint(.white)
          .padding(.trailing, 8)
          .accessibilityLabel("Volume".localized)
          .transition(.opacity.combined(with: .move(edge: .leading)))
      }
    }
    .modifier(LiveButtonCapsule())
    .animation(.smooth(duration: 0.25), value: open)
    .onHover { hovering = $0 }
    .onReceive(player.publisher(for: \.volume)) { new in
      if new != volume, !hovering, !dragging { nudge() }
      volume = new
    }
    .onReceive(player.publisher(for: \.isMuted)) { muted = $0 }
  }

  private func nudge() {
    nudged = true
    nudgeEnd?.cancel()
    nudgeEnd = Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.5))
      if !Task.isCancelled { nudged = false }
    }
  }

  private var symbol: String {
    if muted || volume == 0 { return "speaker.slash.fill" }
    if volume < 0.34 { return "speaker.wave.1.fill" }
    if volume < 0.67 { return "speaker.wave.2.fill" }
    return "speaker.wave.3.fill"
  }
}

/// Subtitles and audio, the stream's own HLS renditions, as menus with the selected one
/// checked — AVKit's. Each shows only when there is a choice to make.
private struct MacLiveMediaMenus: View {
  let item: AVPlayerItem?
  @Environment(\.liveToolSide) private var iconSide
  @State private var legible: AVMediaSelectionGroup?
  @State private var audible: AVMediaSelectionGroup?
  /// Bumped on a pick, so the check marks follow.
  @State private var revision = 0

  var body: some View {
    HStack(spacing: 0) {
      if let legible, !legible.options.isEmpty {
        menu(legible, symbol: "captions.bubble", title: "Subtitles".localized, allowsOff: true)
      }
      if let audible, audible.options.count > 1 {
        menu(audible, symbol: "speaker.wave.2.bubble", title: "Audio".localized, allowsOff: false)
      }
    }
    .task(id: item.map(ObjectIdentifier.init)) {
      legible = nil
      audible = nil
      guard let asset = item?.asset else { return }
      // A channel change while loading: the old item's tracks never land on the new one.
      let legibleGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
      guard !Task.isCancelled else { return }
      legible = legibleGroup
      let audibleGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
      guard !Task.isCancelled else { return }
      audible = audibleGroup
    }
  }

  private func menu(_ group: AVMediaSelectionGroup, symbol: String, title: String,
                    allowsOff: Bool) -> some View {
    let selected = item?.currentMediaSelection.selectedMediaOption(in: group)
    return Menu {
      Section(title) {
        if allowsOff {
          Toggle("Off".localized, isOn: Binding(get: { selected == nil }, set: { _ in
            item?.select(nil, in: group)
            revision += 1
          }))
        }
        ForEach(group.options, id: \.self) { option in
          Toggle(option.displayName, isOn: Binding(get: { selected == option }, set: { _ in
            item?.select(option, in: group)
            revision += 1
          }))
        }
      }
    } label: {
      Image(systemName: symbol)
        .frame(width: iconSide, height: iconSide)
        .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(title)
    .accessibilityLabel(title)
    .id(revision)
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

/// Player › Customize Controls…: a slider for every number of `MacLiveTuning`, applied
/// live to the controls over a playing channel, and Reset back to the defaults.
struct MacLiveTuningView: View {
  static let windowID = "live-controls-tuning"
  @AppStorage(MacLiveControlsStyle.storageKey) private var style = MacLiveControlsStyle.standard
  @AppStorage(MacLiveInfoStyle.storageKey) private var infoStyle = MacLiveInfoStyle.standard
  @AppStorage(MacLiveControlsStyle.splitBarKey) private var splitBar = false
  @AppStorage(MacLiveControlsStyle.timeBackingKey) private var timeBacking = false
  @AppStorage(MacLiveControlsStyle.channelLogoKey) private var channelLogo = false

  var body: some View {
    Form {
      // The Player menu's choices too, so one window holds every knob.
      Section {
        Picker("Live Channel Controls".localized, selection: $style) {
          ForEach(MacLiveControlsStyle.allCases) { Text($0.title).tag($0) }
        }
        Picker("Info_Style_Menu".localized, selection: $infoStyle) {
          ForEach(MacLiveInfoStyle.allCases) { Text($0.title).tag($0) }
        }
        Toggle("Split Bar by Programme".localized, isOn: $splitBar)
        Toggle("Backing Under Time".localized, isOn: $timeBacking)
        Toggle("Channel Logo".localized, isOn: $channelLogo)
      }
      ForEach(groups, id: \.self) { group in
        Section(group) {
          ForEach(MacLiveTuning.allCases.filter { $0.group == group }) { tuning in
            MacLiveTuningRow(tuning: tuning)
          }
        }
      }
      Section {
        HStack {
          Text("Controls stay on while this window is open.".localized)
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          Button("Reset".localized) { MacLiveTuning.reset() }
        }
      }
    }
    .formStyle(.grouped)
    .onAppear { MacLiveChrome.setTuningOpen(true) }
    .onDisappear { MacLiveChrome.setTuningOpen(false) }
    .frame(width: 470)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var groups: [String] {
    MacLiveTuning.allCases.reduce(into: []) { if !$0.contains($1.group) { $0.append($1.group) } }
  }
}

private struct MacLiveTuningRow: View {
  let tuning: MacLiveTuning
  @AppStorage private var value: Double

  init(tuning: MacLiveTuning) {
    self.tuning = tuning
    _value = AppStorage(wrappedValue: tuning.standard, tuning.key)
  }

  var body: some View {
    LabeledContent {
      HStack {
        // No step: a stepped macOS slider draws a tick per step.
        Slider(value: Binding(get: { value }, set: { value = ($0 / tuning.step).rounded() * tuning.step }),
               in: tuning.range)
          .frame(width: 170)
        Text(value, format: .number.precision(.fractionLength(tuning.isFraction ? 2 : (tuning.step < 1 ? 1 : 0))))
          .monospacedDigit()
          .frame(width: 40, alignment: .trailing)
      }
    } label: {
      Text(verbatim: tuning.title)
        .foregroundStyle(value == tuning.standard ? .primary : Color.accentColor)
    }
    .contextMenu {
      Button("Reset".localized) { value = tuning.standard }
    }
  }
}
/// The channel's logo on its plate, as its tile on the TV page has it, the height of the
/// channel line's capital letters and a little more — decoded at that size.
private struct MacLiveChannelLogo: View {
  let channel: TVChannel
  @ScaledMetric(relativeTo: .headline) private var height: CGFloat = 26

  var body: some View {
    let size = CGSize(width: height * 16 / 9, height: height)
    ZStack {
      TVChannelLogoPlate.plate(for: channel)
      TVChannelLogoPlate.logo(for: channel, size: size, inset: height / 8)
    }
    .frame(width: size.width, height: size.height)
    .clipShape(.rect(cornerRadius: height / 5))
    .accessibilityHidden(true)
  }
}

extension MacLiveChrome: NSGestureRecognizerDelegate {
  /// The touch tap goes with the window's double-tap (full screen) and AVKit's own.
  func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                         shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool {
    gestureRecognizer === touchTap
  }
}
#endif
