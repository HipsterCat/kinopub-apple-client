//
//  MacPlayerWindowChrome.swift
//  Piratic
//
//  The macOS player window dressed the way IINA dresses its own (Sasha, 2026-11-23):
//  always dark, the title bar over the picture and only while the controls are up, the
//  green button taking the window itself to full screen, the window shaped like the video.
//  Behaviour modelled on IINA's `MainWindowController` (https://github.com/iina/iina,
//  GPLv3) — title bar views faded with the on-screen controls, `contentAspectRatio` from
//  the video size, native full screen — reimplemented here with public AppKit API; no
//  IINA code is copied.
//

#if os(macOS)
import AppKit
import AVKit
import Combine
import PiraticLogging
import OSLog

/// Where a new player window opens: on the screen of the window Play was pressed in.
/// `defaultWindowPlacement` gets only the system's default display on the Mac, which stays
/// the built-in one when the library window is on another (a Sidecar iPad, 2026-12-10).
@MainActor
enum PlayerWindowScreen {
  /// That screen's visible rect in the placement's coordinates, or `nil` to keep the
  /// system's choice: the source is already on the default display, there is no source,
  /// or the placement's coordinates cannot be matched to the screens. The placement
  /// speaks global top-left points (`DisplayProxy.bounds`); AppKit's screens are
  /// bottom-left from the primary screen, so the frames are flipped against it, and used
  /// only when the default display's bounds are one of them flipped that way.
  static func sourceVisibleRect(default display: DisplayProxy) -> CGRect? {
    let window = NSApp.keyWindow ?? NSApp.mainWindow
      ?? NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeMain }
    guard let source = window?.screen, let primary = NSScreen.screens.first else { return nil }
    func flipped(_ rect: CGRect) -> CGRect {
      CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
    guard NSScreen.screens.contains(where: { flipped($0.frame) == display.bounds }),
          flipped(source.frame) != display.bounds else { return nil }
    return flipped(source.visibleFrame)
  }
}

/// `AVPlayerView` that says when it lands in a window. SwiftUI hands the representable its
/// view before the window exists; the window is what the chrome dresses.
final class MacPlayerHostView: AVPlayerView {
  var onWindowChange: ((NSWindow?) -> Void)?
  /// The page AVKit's Share button hands out instead of the stream (`PlayerManager.sharePageURL`).
  var sharePage: (() -> URL?)?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    onWindowChange?(window)
  }
}

/// **AVKit's Share button, with the page of what is playing.** `showsSharingServiceButton`
/// shares the asset's URL — the CDN's stream address — and `AVPlayerView` has no public
/// hook for what it shares. So when a sharing picker opens anchored inside our player view,
/// the same picker opens with the page instead (its title as the preview's name): AVKit's
/// button and the system's popover stay, only the item changes. Any other picker in the app
/// is left alone.
@MainActor
enum PlayerSharePicker {
  private static var installed = false
  /// The picker shown in AVKit's place, held while it is on screen.
  private static var shown: NSSharingServicePicker?

  static func install() {
    guard !installed else { return }
    installed = true
    let cls: AnyClass = NSSharingServicePicker.self
    guard let original = class_getInstanceMethod(cls, #selector(NSSharingServicePicker.show(relativeTo:of:preferredEdge:))),
          let replacement = class_getInstanceMethod(cls, #selector(NSSharingServicePicker.piratic_show(relativeTo:of:preferredEdge:)))
    else {
      Logger.app.error("Player share: NSSharingServicePicker.show not found, AVKit shares the stream")
      return
    }
    method_exchangeImplementations(original, replacement)
  }

  /// The picker to show instead, when `view` sits in a player view that has a page to share.
  fileprivate static func replacement(anchoredTo view: NSView) -> NSSharingServicePicker? {
    var ancestor: NSView? = view
    while let current = ancestor, !(current is MacPlayerHostView) { ancestor = current.superview }
    guard let host = ancestor as? MacPlayerHostView, let page = host.sharePage?() else { return nil }
    let title = host.window?.title ?? ""
    let item: Any = title.isEmpty ? page : NSPreviewRepresentingActivityItem(item: page as NSURL, title: title,
                                                                             image: nil, icon: nil)
    Logger.app.debug("Player share: \(page.absoluteString, privacy: .public)")
    let picker = NSSharingServicePicker(items: [item])
    shown = picker
    return picker
  }
}

extension NSSharingServicePicker {
  /// Swapped with `show(relativeTo:of:preferredEdge:)` by `PlayerSharePicker.install()`: a call
  /// here runs the system's original.
  /// Main actor: AppKit presents pickers on the main thread, and the `@objc` thunk checks it.
  @MainActor @objc fileprivate func piratic_show(relativeTo rect: NSRect, of view: NSView, preferredEdge: NSRectEdge) {
    if let picker = PlayerSharePicker.replacement(anchoredTo: view), picker !== self {
      picker.piratic_show(relativeTo: rect, of: view, preferredEdge: preferredEdge)
    } else {
      piratic_show(relativeTo: rect, of: view, preferredEdge: preferredEdge)
    }
  }
}

@MainActor
final class MacPlayerWindowChrome: NSObject, NSGestureRecognizerDelegate {

  /// Runs once the window is in full screen — the controls leave at once there.
  var onEnterFullScreen: (() -> Void)?

  private weak var window: NSWindow?
  private weak var playerView: AVPlayerView?
  private weak var manager: PlayerManager?
  private var controlsVisible = true
  private var controlsCancellable: AnyCancellable?
  private var windowTokens: [NSObjectProtocol] = []
  private var sizeObservation: NSKeyValueObservation?
  private var itemObservation: NSKeyValueObservation?
  /// The video size the window was last shaped to, so a same-size item does not move it.
  private var shapedFor: CGSize?
  private var hoverRecheck: Timer?
  private var doubleClick: NSClickGestureRecognizer?
  private var appearanceObservation: NSKeyValueObservation?
  private var behaviorObservation: NSKeyValueObservation?
  private weak var titlebarBacking: NSVisualEffectView?
  /// A channel: no strip behind the traffic lights, which float over the picture as in
  /// the system player (Sasha, 2026-12-02). A film keeps the frosted strip with its name.
  var bareTitlebar = false {
    didSet { titlebarBacking?.isHidden = bareTitlebar }
  }

  // MARK: Attach

  func attach(to playerView: AVPlayerView, manager: PlayerManager,
              controlsVisible: AnyPublisher<Bool, Never>) {
    self.playerView = playerView
    controlsCancellable = controlsVisible
      .removeDuplicates()
      .sink { [weak self] visible in
        MainActor.assumeIsolated { self?.controlsChanged(visible) }
      }
    if doubleClick == nil {
      let recognizer = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked(_:)))
      recognizer.numberOfClicksRequired = 2
      // The clicks wait for the recognizer: AVKit takes a double-click on its content
      // view as «enter *its* full screen» (a detached window of its own), and with the
      // clicks passed through both full screens opened at once — the window's and AVKit's
      // — leaving AVKit's content view constrained to width 0 (Sasha's log, 2026-11-24).
      // A recognized double-click is the window's alone; single clicks arrive a double-click
      // interval late, as in IINA. Clicks on AVKit's controls are not held (see the
      // delegate below).
      recognizer.delaysPrimaryMouseButtonEvents = true
      recognizer.delegate = self
      playerView.addGestureRecognizer(recognizer)
      doubleClick = recognizer
    }
    follow(manager)
    adopt(playerView.window)
  }

  func detach() {
    controlsCancellable = nil
    appearanceObservation = nil
    behaviorObservation = nil
    sizeObservation = nil
    itemObservation = nil
    hoverRecheck?.invalidate()
    hoverRecheck = nil
    windowTokens.forEach(NotificationCenter.default.removeObserver)
    windowTokens = []
    if let doubleClick { playerView?.removeGestureRecognizer(doubleClick) }
    doubleClick = nil
    setTitlebar(visible: true, animated: false)
  }

  /// Watches the video size of whatever `manager` plays now (a next episode retargets the
  /// same player, so the item, not the player, is what changes).
  func follow(_ manager: PlayerManager) {
    guard self.manager !== manager else { return }
    self.manager = manager
    itemObservation = manager.player.observe(\.currentItem, options: [.initial, .new]) { [weak self] player, _ in
      MainActor.assumeIsolated { self?.observeSize(of: player.currentItem) }
    }
  }

  /// Dresses the window the player view landed in. AVKit's own Picture in Picture and
  /// full screen move the picture, not the view, so this is the player window throughout.
  func adopt(_ window: NSWindow?) {
    guard let window, window !== self.window else { return }
    self.window = window
    Logger.app.info("Player window: adopted, collectionBehavior=\(window.collectionBehavior.rawValue) appearance=\(window.appearance?.name.rawValue ?? "nil", privacy: .public)")
    dress(window)
    // SwiftUI finishes its own window setup after the view lands, and puts back the
    // scene's appearance and «+» zoom over ours (seen on Sasha's Mac, 2026-11-23).
    DispatchQueue.main.async { [weak self, weak window] in
      guard let self, let window else { return }
      self.dress(window)
      Logger.app.info("Player window: dressed, collectionBehavior=\(window.collectionBehavior.rawValue) appearance=\(window.appearance?.name.rawValue ?? "nil", privacy: .public)")
    }
    appearanceObservation = window.observe(\.appearance, options: [.new]) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.redress() }
    }
    // SwiftUI puts the scene's `.auxiliary | .fullScreenAuxiliary` back on its own later
    // updates (a channel's title leaving the title bar is one, 2026-12-02) — and the
    // green button turns into a «+» zoom again until the window is next keyed or resized.
    behaviorObservation = window.observe(\.collectionBehavior, options: [.new]) { [weak self] _, _ in
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.redress() } }
    }

    windowTokens.forEach(NotificationCenter.default.removeObserver)
    let center = NotificationCenter.default
    windowTokens = [
      // Cheap when nothing changed; catches SwiftUI re-applying the scene's settings.
      center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.redress() }
      },
      center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.redress() }
      },
      center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.setTitlebar(visible: true, animated: false) }
      },
      center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.onEnterFullScreen?() }
      },
      center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.setTitlebar(visible: self.controlsVisible, animated: false)
          self.shapeWindow(force: true)
        }
      },
    ]
    shapeWindow(force: true)
    setTitlebar(visible: controlsVisible, animated: false)
  }

  private static let dark = NSAppearance(named: .darkAqua)

  private func redress() {
    if let window { dress(window) }
  }

  /// The window's dress, re-applied whenever SwiftUI may have put its own back. Every
  /// line is a no-op when already so.
  private func dress(_ window: NSWindow) {
    // Always dark, as every video player is: the title over the picture followed the
    // system theme and went black on black in Light mode (Sasha, 2026-11-23).
    if window.appearance?.name != .darkAqua { window.appearance = Self.dark }
    if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
    if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
    // Never a tab of the library window — automatic tabbing is on for Finder-style
    // library tabs (KP-105); a film is its own frame, not a document tab.
    if window.tabbingMode != .disallowed { window.tabbingMode = .disallowed }
    // The green button is this window's full screen, not a «+» zoom.
    var behavior = window.collectionBehavior
    // SwiftUI opens this scene as `.auxiliary | .fullScreenAuxiliary` (logged on macOS 27.2,
    // 2026-11-23): a «+» zoom, and a window kept out of Window ›, the Dock's window list
    // and ⌘` — not the separate window Sasha asked for.
    behavior.remove([.fullScreenAuxiliary, .fullScreenNone, .auxiliary, .transient])
    behavior.insert([.fullScreenPrimary, .managed, .participatesInCycle])
    if behavior != window.collectionBehavior { window.collectionBehavior = behavior }
    if window.backgroundColor != .black { window.backgroundColor = .black }
    // A window of its own in Window › and the Dock's window list, as IINA's player is.
    if window.isExcludedFromWindowsMenu { window.isExcludedFromWindowsMenu = false }
    installTitlebarBacking(in: window)
  }

  /// IINA's title bar sits on a dark frosted strip (its `titleBarView`), so the title and
  /// the traffic lights read over any picture. A transparent title bar alone had nothing
  /// under them (Sasha, 2026-11-23). The strip lives in the title bar view, under the
  /// buttons, and fades with it.
  private func installTitlebarBacking(in window: NSWindow) {
    guard let titlebar = window.standardWindowButton(.closeButton)?.superview else { return }
    titlebar.superview?.appearance = Self.dark
    if let backing = titlebarBacking, backing.superview === titlebar { return }
    titlebarBacking?.removeFromSuperview()
    let backing = NSVisualEffectView(frame: titlebar.bounds)
    backing.material = .hudWindow
    backing.blendingMode = .withinWindow
    backing.state = .active
    backing.appearance = Self.dark
    backing.autoresizingMask = [.width, .height]
    backing.isHidden = bareTitlebar
    titlebar.addSubview(backing, positioned: .below, relativeTo: nil)
    titlebarBacking = backing
  }

  // MARK: Title bar follows the controls

  /// The title bar comes and goes with AVKit's controls, as IINA's does with its OSC: up
  /// while the pointer moves over the picture, gone with the controls when it idles or
  /// leaves. It stays while the pointer is on the title bar itself, so the traffic lights
  /// and a drag by the title never vanish under it.
  private func controlsChanged(_ visible: Bool) {
    controlsVisible = visible
    hoverRecheck?.invalidate()
    hoverRecheck = nil
    setTitlebar(visible: visible || pointerOnTitlebar, animated: true)
    if !visible, pointerOnTitlebar { scheduleHoverRecheck() }
  }

  private func scheduleHoverRecheck() {
    // The timer is ended through `hoverRecheck`, never captured: `controlsChanged` also
    // ends it when the controls come back.
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !self.controlsVisible, !self.pointerOnTitlebar else { return }
        self.hoverRecheck?.invalidate()
        self.hoverRecheck = nil
        self.setTitlebar(visible: false, animated: true)
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    hoverRecheck = timer
  }

  /// `NSTitlebarContainerView`: the strip with the traffic lights, the title and the
  /// toolbar. Its alpha is what fades; the window keeps its frame and its drag area.
  private var titlebarContainer: NSView? {
    window?.standardWindowButton(.closeButton)?.superview?.superview
  }

  private var pointerOnTitlebar: Bool {
    guard let window, window.isVisible, let container = titlebarContainer else { return false }
    let frame = window.convertToScreen(container.convert(container.bounds, to: nil))
    return frame.contains(NSEvent.mouseLocation)
  }

  private func setTitlebar(visible: Bool, animated: Bool) {
    guard let window, let container = titlebarContainer else { return }
    // Full screen has the system's own title bar, revealed from the top edge.
    let alpha: CGFloat = (visible || window.styleMask.contains(.fullScreen)) ? 1 : 0
    guard container.alphaValue != alpha else { return }
    if animated {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = alpha > 0 ? 0.15 : 0.35
        container.animator().alphaValue = alpha
      }
    } else {
      container.alphaValue = alpha
    }
  }

  // MARK: Window shaped like the video

  private func observeSize(of item: AVPlayerItem?) {
    sizeObservation = item?.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
      MainActor.assumeIsolated { self?.shapeWindow(force: false) }
    }
  }

  /// IINA's window takes the video's shape and keeps it while resized
  /// (`contentAspectRatio`), so there are no black bars around the picture. The width stays
  /// where the viewer put it; the height follows, centred on where the window was.
  private func shapeWindow(force: Bool) {
    guard let window, !window.styleMask.contains(.fullScreen),
          let size = manager?.player.currentItem?.presentationSize,
          size.width > 0, size.height > 0 else { return }
    if !force, let shapedFor, shapedFor == size { return }
    shapedFor = size
    window.contentAspectRatio = size
    let content = window.contentRect(forFrameRect: window.frame)
    var height = (content.width * size.height / size.width).rounded()
    var width = content.width
    if let visible = window.screen?.visibleFrame, height > visible.height {
      height = visible.height
      width = (height * size.width / size.height).rounded()
    }
    guard abs(height - content.height) > 1 || abs(width - content.width) > 1 else { return }
    var target = NSRect(x: content.midX - width / 2, y: content.midY - height / 2,
                        width: width, height: height)
    target = window.frameRect(forContentRect: target)
    if let visible = window.screen?.visibleFrame {
      target.origin.y = min(max(target.origin.y, visible.minY), visible.maxY - target.height)
      target.origin.x = min(max(target.origin.x, visible.minX), visible.maxX - target.width)
    }
    window.setFrame(target, display: true, animate: window.isVisible)
  }

  // MARK: Double-click

  /// A double-click on the picture toggles full screen, as in IINA and QuickTime. Not on
  /// AVKit's controls: a fast double-click on a button there is two presses of it.
  @objc private func doubleClicked(_ recognizer: NSClickGestureRecognizer) {
    guard recognizer.state == .ended else { return }
    window?.toggleFullScreen(nil)
  }

  func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                         shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
    guard let playerView else { return false }
    let point = playerView.convert(event.locationInWindow, from: nil)
    guard let hit = playerView.hitTest(point) else { return true }
    var view: NSView? = hit
    while let current = view, current !== playerView {
      if current is NSControl { return false }
      let name = String(describing: type(of: current))
      if name.contains("Button") || name.contains("Slider") || name.contains("Scrubber")
          || name.contains("Controls") && !name.contains("ContentView") {
        return false
      }
      view = current.superview
    }
    return true
  }
}
#endif

#if os(macOS)
import SwiftUI

/// A page's semantic name for Window ›, independent of the title its toolbar currently
/// draws. Title and Home pages deliberately blank the toolbar over their hero; that must
/// not turn their window into another anonymous «Piratic» in the menu.
struct MacWindowMenuTitleKey: PreferenceKey {
  static let defaultValue: String? = nil

  static func reduce(value: inout String?, nextValue: () -> String?) {
    guard let next = nextValue(), !next.isEmpty else { return }
    value = next
  }
}

/// Puts the hosting window in Window › and the Dock's window list, with the system's check
/// mark on the active one. `.commandsRemoved()` on a `Window` scene takes the window out of
/// that list along with its menu item; the player and Settings windows are windows of
/// their own and belong in it (Sasha, 2026-11-23).
///
/// `disallowTabbing` keeps utility / player windows out of the library's Finder-style
/// tab group (KP-105).
private struct WindowMenuListing: NSViewRepresentable {
  var disallowTabbing: Bool
  var fallbackTitle: String?
  var title: String?

  final class Probe: NSView {
    var disallowTabbing = false
    var fallbackTitle: String?
    var title: String?
    private var titleObservation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      titleObservation?.invalidate()
      titleObservation = window?.observe(\.title, options: [.new]) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.list() }
      }
      list()
      // SwiftUI finishes setting the scene's window up after the first attach.
      DispatchQueue.main.async { [weak self] in self?.list() }
    }

    func list() {
      guard let window else { return }
      if window.isExcludedFromWindowsMenu { window.isExcludedFromWindowsMenu = false }
      // `Window` scenes open `.auxiliary`, which keeps a window out of the list and ⌘`.
      var behavior = window.collectionBehavior
      behavior.remove([.auxiliary, .transient])
      behavior.insert([.managed, .participatesInCycle])
      if behavior != window.collectionBehavior { window.collectionBehavior = behavior }
      if disallowTabbing, window.tabbingMode != .disallowed {
        window.tabbingMode = .disallowed
      }
      // The visible toolbar title may intentionally be empty over a hero. Prefer the
      // page's semantic name, then the ordinary window title (the player sets it directly),
      // and only then the name supplied when the window was opened or the app's name.
      let listedTitle = [title, window.title, fallbackTitle]
        .compactMap { $0 }
        .first { !$0.isEmpty } ?? Bundle.main.appDisplayName
      NSApp.changeWindowsItem(window, title: listedTitle, filename: false)
    }
  }

  func makeNSView(context: Context) -> Probe {
    let view = Probe()
    view.isHidden = true
    view.disallowTabbing = disallowTabbing
    view.fallbackTitle = fallbackTitle
    view.title = title
    return view
  }

  func updateNSView(_ nsView: Probe, context: Context) {
    nsView.disallowTabbing = disallowTabbing
    nsView.fallbackTitle = fallbackTitle
    nsView.title = title
    nsView.list()
  }
}

private struct WindowMenuListingModifier: ViewModifier {
  let disallowTabbing: Bool
  let fallbackTitle: String?
  @State private var title: String?

  func body(content: Content) -> some View {
    content
      .onPreferenceChange(MacWindowMenuTitleKey.self) { title = $0 }
      .background(WindowMenuListing(disallowTabbing: disallowTabbing,
                                    fallbackTitle: fallbackTitle, title: title))
  }
}

extension View {
  /// See `WindowMenuListing`. Library windows keep default tabbing; pass
  /// `disallowTabbing: true` for player / Settings / About / Activity. `fallbackTitle`
  /// names a newly opened content window before its page has finished loading.
  func listedInWindowMenu(fallbackTitle: String? = nil, disallowTabbing: Bool = false) -> some View {
    modifier(WindowMenuListingModifier(disallowTabbing: disallowTabbing, fallbackTitle: fallbackTitle))
  }
}
#endif
