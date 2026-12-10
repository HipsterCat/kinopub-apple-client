//
//  TouchInput.swift
//  PiraticUI
//
//  Touch on a Mac with a touch display, or with an iPad as a Sidecar display (macOS 27).
//  Apple: touch is a secondary input on the Mac, the layout and control sizes stay the
//  pointer's, and what only the pointer could reach (a control shown under it, a click
//  outside a panel caught by an `NSEvent` monitor) needs a touch path of its own
//  (HIG Gestures › macOS, Pointing devices › Touch support for hidden controls; AppKit
//  «Adopting gesture recognizers in your app»).
//
//  Two touch-only paths, each silent for the mouse and trackpad, which keep working as
//  they did:
//  - `onDirectTouchTap` — a tap of a finger on a view (`SpatialTapGesture` with
//    `inputKinds: .directTouch`, macOS 27), alongside the view's own gestures;
//  - `onWindowTouchTap` — a tap anywhere in the window, for «tap outside closes». Direct
//    touches never reach `NSEvent` monitors (AppKit delivers them only to gesture
//    recognizers), so a monitor-based outside click needs this beside it.
//

#if os(macOS)
import AppKit
import SwiftUI

public extension View {
  /// `action` on a finger's tap on this view (macOS 27+); clicks and the view's own
  /// gestures are untouched, and before macOS 27 nothing is added.
  func onDirectTouchTap(perform action: @escaping () -> Void) -> some View {
    modifier(DirectTouchTap(action: action))
  }

  /// `action` with the point, in the window's top-left coordinates, of every finger's tap
  /// anywhere in this view's window while `isActive` (macOS 27+). Recognized alongside
  /// whatever the tap lands on, which still gets it. `inSheetParent`: the window this
  /// view's sheet hangs from instead (a tap beside a window sheet).
  func onWindowTouchTap(isActive: Bool, inSheetParent: Bool = false,
                        perform action: @escaping (CGPoint) -> Void) -> some View {
    background(WindowTouchTapReader(isActive: isActive, inSheetParent: inSheetParent, action: action)
      .allowsHitTesting(false))
  }
}

private struct DirectTouchTap: ViewModifier {
  let action: () -> Void

  func body(content: Content) -> some View {
    if #available(macOS 27.0, *) {
      content.simultaneousGesture(
        SpatialTapGesture(inputKinds: .directTouch).onEnded { _ in action() })
    } else {
      content
    }
  }
}

private struct WindowTouchTapReader: NSViewRepresentable {
  let isActive: Bool
  let inSheetParent: Bool
  let action: (CGPoint) -> Void

  func makeNSView(context: Context) -> ProbeView { ProbeView() }

  func updateNSView(_ view: ProbeView, context: Context) {
    view.watcher.action = action
    view.inSheetParent = inSheetParent
    view.isActive = isActive
  }

  static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
    view.watcher.detach()
  }

  final class ProbeView: NSView {
    let watcher = WindowTouchTapWatcher()
    var inSheetParent = false
    var isActive = false {
      didSet { if isActive != oldValue { sync() } }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      sync()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func sync(retries: Int = 5) {
      let target = inSheetParent ? window?.sheetParent : window
      if isActive, let target {
        watcher.attach(to: target)
      } else {
        watcher.detach()
        // A sheet's view is in its window before the window hangs from its parent.
        if isActive, inSheetParent, window != nil, retries > 0 {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.sync(retries: retries - 1)
          }
        }
      }
    }
  }
}

/// One touch-only click recognizer on a window's content view. `buttonMask = 0` keeps it
/// off the mouse (AppKit's own pattern for adding touch beside pointer code), it never
/// delays the clicks under it, and it recognizes alongside every other recognizer, so
/// the tapped control still acts.
@MainActor
public final class WindowTouchTapWatcher: NSObject, NSGestureRecognizerDelegate {
  public var action: ((CGPoint) -> Void)?
  private var recognizer: NSClickGestureRecognizer?

  public override init() {}

  public func attach(to window: NSWindow) {
    guard #available(macOS 27.0, *), let content = window.contentView else { return }
    if let recognizer, recognizer.view === content { return }
    detach()
    let recognizer = NSClickGestureRecognizer(target: self, action: #selector(tapped(_:)))
    recognizer.buttonMask = 0
    recognizer.allowedTouchTypes = .direct
    recognizer.delaysPrimaryMouseButtonEvents = false
    recognizer.delegate = self
    content.addGestureRecognizer(recognizer)
    self.recognizer = recognizer
  }

  public func detach() {
    if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
    recognizer = nil
  }

  @objc private func tapped(_ recognizer: NSClickGestureRecognizer) {
    guard recognizer.state == .ended, let content = recognizer.view else { return }
    let point = recognizer.location(in: nil)
    action?(CGPoint(x: point.x, y: content.bounds.height - point.y))
  }

  public func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                                shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool {
    true
  }
}
#endif
