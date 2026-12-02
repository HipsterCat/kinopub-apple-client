//
//  HeroVideo.swift
//  PiraticUI
//
//  A hero's trailer as this package sees it: which title's video is up, on which
//  `AVPlayer`, and the bare layer that draws it. The app owns the one player and decides
//  what plays (`HomeHeroTrailer`, `TrailerPreviewModel`); the hero only says which title
//  is settled and visible, and draws the video over that title's picture while it plays.
//

import AVFoundation
import SwiftUI

/// The video a hero shows over a title's picture.
public struct HeroVideoPlayback: Equatable {
  public let cardID: Int
  public let player: AVPlayer

  public init(cardID: Int, player: AVPlayer) {
    self.cardID = cardID
    self.player = player
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.cardID == rhs.cardID && lhs.player === rhs.player
  }
}

/// What plays behind the Home hero (`HomeHeroCarousel`). An `@Observable` class in the
/// app: the carousel reads `playing` in its body, so only a trailer starting or ending
/// redraws it.
@MainActor
public protocol HeroVideoSource: AnyObject {
  /// The title whose video is ready and playing now, nil while the picture shows.
  var playing: HeroVideoPlayback? { get }
  /// The title whose video is on its way or playing: the hero does not turn away from it
  /// meanwhile, as the Apple TV app's banner waits for its preview. The source lets go
  /// of a video that takes too long to come.
  var holdingID: Int? { get }
  /// The title the hero would play: settled (no turn running), its picture presented,
  /// the hero on screen in a page someone is looking at. Nil whenever it must not play.
  func want(_ cardID: Int?)
}

public extension EnvironmentValues {
  /// The Home hero's trailer, set by the page that owns it; nil = pictures only.
  @Entry var heroVideo: (any HeroVideoSource)? = nil
}

/// The trailer as a bare `AVPlayerLayer`. `VideoPlayer` brings the transport UI and
/// its own focus behaviour along, and fits the video inside the frame — behind a
/// title it has to fill the hero and stay out of the way instead.
public struct TrailerVideoLayer {
  let player: AVPlayer
  var gravity: AVLayerVideoGravity

  public init(player: AVPlayer, gravity: AVLayerVideoGravity = .resizeAspectFill) {
    self.player = player
    self.gravity = gravity
  }
}

#if os(macOS)
extension TrailerVideoLayer: NSViewRepresentable {
  public func makeNSView(context: Context) -> TrailerLayerHostView {
    TrailerLayerHostView(player: player, gravity: gravity)
  }

  public func updateNSView(_ view: TrailerLayerHostView, context: Context) {
    if view.playerLayer.player !== player { view.playerLayer.player = player }
    if view.playerLayer.videoGravity != gravity { view.playerLayer.videoGravity = gravity }
  }
}

/// The `AVPlayerLayer` *is* the view's backing layer — the AppKit twin of the
/// `layerClass` override the UIKit side uses.
///
/// It used to be a sublayer of a plain `CALayer`, with `layout()` copying `bounds`
/// onto it by hand. Assigning `layer` after `wantsLayer` leaves the view host-backed
/// rather than layer-backed, so that `layout()` did not reliably fire on resize and
/// the video kept whatever frame it was first given — which is why aspect-fill looked
/// like it was fitting: the layer was simply the wrong size for the hero. A backing
/// layer tracks bounds itself, and there is nothing left to keep in sync.
public final class TrailerLayerHostView: NSView {

  public var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

  public override func makeBackingLayer() -> CALayer {
    AVPlayerLayer()
  }

  init(player: AVPlayer, gravity: AVLayerVideoGravity) {
    super.init(frame: .zero)
    wantsLayer = true
    // Without this the layer animates its way to every new size as the window resizes.
    layerContentsRedrawPolicy = .duringViewResize
    playerLayer.player = player
    playerLayer.videoGravity = gravity
    readiness.attach(to: playerLayer)
  }

  private let readiness = TrailerLayerReadiness()

  // Clicks go to whatever is under the video (the hero's page, its tap to open).
  public override func hitTest(_ point: NSPoint) -> NSView? { nil }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}
#else
extension TrailerVideoLayer: UIViewRepresentable {
  public func makeUIView(context: Context) -> TrailerLayerHostView {
    TrailerLayerHostView(player: player, gravity: gravity)
  }

  public func updateUIView(_ view: TrailerLayerHostView, context: Context) {
    if view.playerLayer.player !== player { view.playerLayer.player = player }
    if view.playerLayer.videoGravity != gravity { view.playerLayer.videoGravity = gravity }
  }
}

public final class TrailerLayerHostView: UIView {

  public override class var layerClass: AnyClass { AVPlayerLayer.self }

  public var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

  init(player: AVPlayer, gravity: AVLayerVideoGravity) {
    super.init(frame: .zero)
    playerLayer.player = player
    playerLayer.videoGravity = gravity
    isUserInteractionEnabled = false
    readiness.attach(to: playerLayer)
  }

  private let readiness = TrailerLayerReadiness()

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}
#endif

/// The layer stays transparent until it has a frame to draw (`isReadyForDisplay`), then
/// fades in. The model calls a trailer ready once its item is ready and any seek back to
/// where it was left is done; the layer itself can still be a couple of frames behind
/// that on the Mac, which showed as black over the picture. Seen again after a new
/// player is attached (a trailer taken back), it waits again.
final class TrailerLayerReadiness: NSObject {
  private var observation: NSKeyValueObservation?
  private var playerObservation: NSKeyValueObservation?

  func attach(to layer: AVPlayerLayer) {
    layer.opacity = layer.isReadyForDisplay ? 1 : 0
    observation = layer.observe(\.isReadyForDisplay, options: [.new]) { layer, _ in
      // KVO may call back off the main thread; the layer is only touched on main.
      nonisolated(unsafe) let layer = layer
      DispatchQueue.main.async { Self.apply(layer) }
    }
    playerObservation = layer.observe(\.player, options: [.new]) { layer, _ in
      // KVO may call back off the main thread; the layer is only touched on main.
      nonisolated(unsafe) let layer = layer
      DispatchQueue.main.async { Self.apply(layer) }
    }
  }

  private static func apply(_ layer: AVPlayerLayer) {
    let target: Float = layer.isReadyForDisplay ? 1 : 0
    guard layer.opacity != target else { return }
    CATransaction.begin()
    CATransaction.setAnimationDuration(target == 1 ? 0.25 : 0)
    layer.opacity = target
    CATransaction.commit()
  }

  deinit {
    observation?.invalidate()
    playerObservation?.invalidate()
  }
}
