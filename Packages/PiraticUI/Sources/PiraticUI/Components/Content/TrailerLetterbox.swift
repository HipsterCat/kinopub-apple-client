//
//  TrailerLetterbox.swift
//  PiraticUI
//
//  Black bars burned into a trailer's picture. TVOE and kino.pub trailers of scope films
//  come as 16:9 files with the 2.39:1 (or wider) picture letterboxed inside: aspect-fill
//  of the file still left thick black bands across the hero (Sasha, 2026-12-09, Home
//  banner «Клэйфейс»). The hero fills its box with the picture itself, so the bars are
//  read off the decoded frames and scaled out of view.
//

import AVFoundation
import CoreVideo
import Foundation
import QuartzCore

/// The picture inside a trailer's frame, in unit coordinates of the frame (top-left
/// origin), and the frame's aspect.
public struct TrailerPictureCrop: Equatable, Sendable {
  public var rect: CGRect
  public var frameAspect: CGFloat

  /// The frame of the whole video inside `bounds` so that `rect` aspect-fills `bounds`,
  /// centred on it.
  func videoFrame(in bounds: CGSize) -> CGRect {
    guard bounds.width > 0, bounds.height > 0, rect.width > 0, rect.height > 0,
          frameAspect > 0 else { return CGRect(origin: .zero, size: bounds) }
    let width = max(bounds.width / rect.width, bounds.height * frameAspect / rect.height)
    let height = width / frameAspect
    return CGRect(x: bounds.width / 2 - rect.midX * width,
                  y: bounds.height / 2 - rect.midY * height,
                  width: width, height: height)
  }
}

/// Where a trailer's own picture began past its opening logo, in seconds of the item, as
/// the hero's frame reader saw it: the app keeps it so the next preview of that stream
/// starts there.
@MainActor
public enum TrailerIntroReport {
  public static var onMeasured: (@MainActor (_ url: URL, _ seconds: Double) -> Void)?

  /// Calls `body` once the player's picture is the film's (at once if it already is).
  public static func whenPastIntro(of player: AVPlayer, _ body: @escaping @MainActor () -> Void) {
    let detector = TrailerLetterboxDetector.shared(for: player)
    if detector.isPastIntro { return body() }
    let token = Token()
    token.id = detector.observe { [weak detector] in
      guard let detector, detector.isPastIntro, let id = token.id else { return }
      token.id = nil
      detector.stopObserving(id)
      body()
    }
  }

  @MainActor private final class Token { var id: UUID? }

  /// A trailer taken back where it was left: its picture is the film's already, and a
  /// dark shot there is no logo to measure.
  public static func skipIntro(of player: AVPlayer) {
    TrailerLetterboxDetector.shared(for: player).skipIntro()
  }
}

/// Reads a player's frames for burned-in letterbox (and pillarbox) bars, once per item.
///
/// A few frames a second for the first stretch of the trailer, scaled down to a small
/// buffer by the video output. A row (column) is a bar while it is black end to end. A
/// frame counts only when its picture still covers most of it — a studio logo or a fade
/// on black is not a letterbox — and the crop is the same on both sides (the smaller
/// one), so a dark floor or sky is never taken for a bar. The first answer needs two
/// frames that agree; later frames only ever let the crop out, never in.
@MainActor
final class TrailerLetterboxDetector {

  /// One per player: every view showing it shares the answer.
  private static let detectors = NSMapTable<AVPlayer, TrailerLetterboxDetector>.weakToStrongObjects()

  static func shared(for player: AVPlayer) -> TrailerLetterboxDetector {
    if let detector = detectors.object(forKey: player) { return detector }
    let detector = TrailerLetterboxDetector(player: player)
    detectors.setObject(detector, forKey: player)
    return detector
  }

  /// Nil until decided, and for a frame without bars.
  private(set) var crop: TrailerPictureCrop?
  /// True once the first answer is in (bars or none), or the detector gave up.
  private(set) var isDecided = false
  /// True once the picture is the film's: a studio or service logo on black or on a flat
  /// card, a fade, at the start of the trailer is read past with the video kept hidden
  /// (Sasha, 2026-12-10: «раз мы смотрим трейлеры… понимать какую часть скипать»).
  private(set) var isPastIntro = false


  private weak var player: AVPlayer?
  private var item: AVPlayerItem?
  private var output: AVPlayerItemVideoOutput?
  private var timer: Timer?
  private var itemObservation: NSKeyValueObservation?
  private var listeners: [UUID: @MainActor () -> Void] = [:]

  /// Insets (top/bottom, left/right) as fractions of the frame.
  private var vertical: CGFloat?
  private var horizontal: CGFloat?
  private var lastFrame: (vertical: CGFloat, horizontal: CGFloat)?
  /// The first film-like frame of a run of them, and whether an intro frame came first.
  private var contentFrom: Double?
  private var contentFrames = 0
  private var sawIntro = false
  /// Set before the item comes: a resumed trailer.
  private var introSkipped = false
  /// When the item was first seen ready.
  private var readyAt: Date?
  /// Where in the trailer reading began (a trailer taken back resumes mid-way).
  private var readFrom: Double?

  /// Sampling rate and how long it reads the trailer; an undecided detector says "no
  /// bars" after `decideBy` so the video is never held back for it.
  private static let interval: TimeInterval = 0.25
  private static let readFor: TimeInterval = 20
  static let decideBy: TimeInterval = 1.5
  /// The grid read off each frame: rows finer than columns, since a scope trailer's bars
  /// are top and bottom (one row ≈ 3 source rows of 1080).
  nonisolated static let sampleWidth = 192
  nonisolated static let sampleHeight = 360
  /// Never more than this taken from a side: wider than 2.76:1 in 16:9 is not a film.
  nonisolated private static let maxInset: CGFloat = 0.2
  /// Less than this is noise or an encoder's edge line, not a bar.
  private static let minInset: CGFloat = 0.02
  /// Film-like frames in a row that end the intro (half a second).
  private static let contentRun = 2
  /// Longest intro read past: a trailer still dark by then opens on a dark shot.
  private static let maxIntro: Double = 15
  /// An intro is looked for only when reading starts this near the top (not a resume).
  private static let introZone: Double = 20

  private init(player: AVPlayer) {
    self.player = player
    itemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] player, _ in
      DispatchQueue.main.async { self?.attach(player.currentItem) }
    }
  }

  /// Called on the main actor when `crop` or `isDecided` changes.
  func observe(_ listener: @escaping @MainActor () -> Void) -> UUID {
    let id = UUID()
    listeners[id] = listener
    return id
  }

  func stopObserving(_ id: UUID) {
    listeners[id] = nil
  }

  private func attach(_ newItem: AVPlayerItem?) {
    guard newItem !== item else { return }
    if let item, let output { item.remove(output) }
    timer?.invalidate()
    timer = nil
    item = newItem
    output = nil
    crop = nil
    isDecided = false
    isPastIntro = introSkipped
    contentFrom = nil
    contentFrames = 0
    sawIntro = false
    vertical = nil
    horizontal = nil
    lastFrame = nil
    readyAt = nil
    readFrom = nil
    notify()
    guard let newItem else { return }
    // The decoder's own frames, full size, in its own 4:2:0 format: only the luma plane
    // is read, on a coarse grid. Never a small size here: asked for 192×360, the output
    // sometimes became what the player decoded for everyone, and the banner showed the
    // trailer at ~100 rows («шакалистое», «размера леттербокс скринов», Sasha 2026-12-10)
    // until AVKit's full screen set the pipeline up again.
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
      ],
    ])
    output.suppressesPlayerRendering = false
    newItem.add(output)
    self.output = output
    let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.sample() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  private func sample() {
    guard let item, let output else { return }
    // The trailer's player was torn down (yield, restart, end): the map table keeps this
    // detector past its weak key, and polling an output whose item lost its player made
    // Core Media log «<<<< Async >>>> signalled err=-12785» four times a second for two
    // minutes per dead trailer (Sasha's console, 2026-12-09). Stop with the player.
    guard let player, player.currentItem === item else {
      finish()
      return
    }
    guard item.status == .readyToPlay else { return }
    // Paused (hero scrolled away, page left): no new frames to read.
    guard player.rate != 0 else { return }
    let readyAt = self.readyAt ?? Date()
    self.readyAt = readyAt
    let elapsed = Date().timeIntervalSince(readyAt)
    if !isDecided, elapsed > Self.decideBy {
      // Nothing usable yet (dark opening): show the video as it is, keep reading.
      isDecided = true
      notify()
    }
    let position = item.currentTime().seconds
    let readFrom = self.readFrom ?? position
    self.readFrom = readFrom
    if !isPastIntro, readFrom > Self.introZone || position - readFrom > Self.maxIntro
        || elapsed > Self.maxIntro * 2 {
      // A resume mid-way, or too long: nothing more is held back.
      endIntro(item: item, at: nil)
    }
    if position - readFrom > Self.readFor || elapsed > Self.readFor * 6 {
      finish()
      return
    }
    let time = output.itemTime(forHostTime: CACurrentMediaTime())
    guard output.hasNewPixelBuffer(forItemTime: time),
          let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
    if !isPastIntro {
      if Self.isIntro(buffer) {
        sawIntro = true
        contentFrom = nil
        contentFrames = 0
      } else {
        let from = contentFrom ?? time.seconds
        contentFrom = from
        contentFrames += 1
        if contentFrames >= Self.contentRun { endIntro(item: item, at: sawIntro ? from : nil) }
      }
    }
    guard let bars = Self.bars(in: buffer) else {
      lastFrame = nil
      return
    }
    defer { lastFrame = bars }
    if vertical == nil {
      // First answer: two frames in a row that agree.
      guard let lastFrame, abs(lastFrame.vertical - bars.vertical) < 0.015,
            abs(lastFrame.horizontal - bars.horizontal) < 0.015 else { return }
      vertical = min(lastFrame.vertical, bars.vertical)
      horizontal = min(lastFrame.horizontal, bars.horizontal)
    } else {
      // Later frames only let the crop out.
      vertical = min(vertical ?? 0, bars.vertical)
      horizontal = min(horizontal ?? 0, bars.horizontal)
    }
    publish(item: item)
  }

  private func publish(item: AVPlayerItem) {
    let v = (vertical ?? 0) >= Self.minInset ? vertical ?? 0 : 0
    let h = (horizontal ?? 0) >= Self.minInset ? horizontal ?? 0 : 0
    let size = item.presentationSize
    let new: TrailerPictureCrop? = (v == 0 && h == 0) || size.width <= 0 || size.height <= 0
      ? nil
      : TrailerPictureCrop(rect: CGRect(x: h, y: v, width: 1 - 2 * h, height: 1 - 2 * v),
                           frameAspect: size.width / size.height)
    // A change under half a percent is not worth a jump of the picture.
    let changed: Bool = {
      switch (crop, new) {
      case (nil, nil): return false
      case let (old?, new?):
        return abs(old.rect.minY - new.rect.minY) > 0.005 || abs(old.rect.minX - new.rect.minX) > 0.005
          || abs(old.frameAspect - new.frameAspect) > 0.01
      default: return true
      }
    }()
    guard changed || !isDecided else { return }
    if changed { crop = new }
    isDecided = true
    notify()
  }

  /// Never reads this player's item for a logo.
  func skipIntro() {
    introSkipped = true
    guard !isPastIntro else { return }
    isPastIntro = true
    notify()
  }

  /// The film's picture from here on; `at`: where it began after an intro, reported once.
  private func endIntro(item: AVPlayerItem, at seconds: Double?) {
    guard !isPastIntro else { return }
    isPastIntro = true
    notify()
    if let seconds, seconds.isFinite, seconds > 0.5, let url = (item.asset as? AVURLAsset)?.url {
      TrailerIntroReport.onMeasured?(url, seconds)
    }
  }

  private func finish() {
    timer?.invalidate()
    timer = nil
    if let item, let output { item.remove(output) }
    output = nil
    // Nothing of a finished trailer is held: the entry can outlive its player.
    item = nil
    if player == nil {
      itemObservation?.invalidate()
      itemObservation = nil
    }
    if !isDecided || !isPastIntro {
      isDecided = true
      isPastIntro = true
      notify()
    }
  }

  isolated deinit {
    timer?.invalidate()
    itemObservation?.invalidate()
    if let item, let output { item.remove(output) }
  }

  private func notify() {
    for listener in listeners.values { listener() }
  }

  /// A logo or a card, not the film: in the middle half of the frame (clear of any
  /// letterbox bars), mostly black (a logo on black, a fade), or one flat tone with little
  /// in it (a coloured service card). Exported for tests.
  nonisolated static func isIntro(_ buffer: CVPixelBuffer) -> Bool {
    guard let frame = LumaGrid(buffer, width: sampleWidth, height: sampleHeight) else { return false }
    defer { frame.close() }
    let width = frame.width, height = frame.height
    var count = 0, dark = 0, sum = 0, squares = 0
    for y in Swift.stride(from: height / 4, to: height * 3 / 4, by: 2) {
      for x in Swift.stride(from: 0, to: width, by: 2) {
        let luma = frame.luma(x, y)
        if luma < 28 { dark += 1 }
        sum += luma
        squares += luma * luma
        count += 1
      }
    }
    guard count > 0 else { return false }
    let mean = Double(sum) / Double(count)
    let deviation = (Double(squares) / Double(count) - mean * mean).squareRoot()
    return Double(dark) / Double(count) >= 0.72 || deviation < 14
  }

  /// Bars on each axis as a fraction of the frame (the smaller of the two sides), nil
  /// for a frame that is mostly black (fade, logo, dark shot).
  nonisolated static func bars(in buffer: CVPixelBuffer) -> (vertical: CGFloat, horizontal: CGFloat)? {
    guard let frame = LumaGrid(buffer, width: sampleWidth, height: sampleHeight) else { return nil }
    defer { frame.close() }
    let width = frame.width, height = frame.height
    let luma = frame.luma
    // Black end to end: nothing brighter than a dark grey, and dark on average.
    func isBlack(_ values: some Sequence<Int>) -> Bool {
      var sum = 0, count = 0
      for value in values {
        if value > 40 { return false }
        sum += value
        count += 1
      }
      return count > 0 && sum / count < 20
    }
    let rowBlack = (0..<height).map { y in isBlack((0..<width).lazy.map { luma($0, y) }) }
    let columnBlack = (0..<width).map { x in isBlack((0..<height).lazy.map { luma(x, $0) }) }
    let top = rowBlack.firstIndex(of: false) ?? height
    let bottom = rowBlack.reversed().firstIndex(of: false) ?? height
    let left = columnBlack.firstIndex(of: false) ?? width
    let right = columnBlack.reversed().firstIndex(of: false) ?? width
    // Two more rows (columns): the bar's edge is soft in the encode and blended by the
    // scaling, and a row that reads as picture can still be mostly black — one row left
    // a 1–2 pt black line along the banner's edges (Sasha, 2026-12-09).
    let vertical = CGFloat(min(top, bottom) + (min(top, bottom) > 0 ? 2 : 0)) / CGFloat(height)
    let horizontal = CGFloat(min(left, right) + (min(left, right) > 0 ? 2 : 0)) / CGFloat(width)
    // The picture must still cover most of the frame on both axes.
    let pictureHeight = 1 - CGFloat(top + bottom) / CGFloat(height)
    let pictureWidth = 1 - CGFloat(left + right) / CGFloat(width)
    guard pictureHeight >= 0.55, pictureWidth >= 0.55 else { return nil }
    return (min(vertical, maxInset), min(horizontal, maxInset))
  }
}

/// A frame's brightness (0–255, full range) on a grid of at most `width`×`height` points
/// spread over the whole picture: BGRA (tests, older outputs) or the decoder's bi-planar
/// 4:2:0, whose luma plane is read as it is. Locked until `close()`.
struct LumaGrid {
  let width: Int
  let height: Int
  private let buffer: CVPixelBuffer
  private let pixels: UnsafePointer<UInt8>
  private let stride: Int
  private let sourceWidth: Int
  private let sourceHeight: Int
  private let bgra: Bool
  private let videoRange: Bool

  init?(_ buffer: CVPixelBuffer, width: Int, height: Int) {
    let format = CVPixelBufferGetPixelFormatType(buffer)
    let bgra = format == kCVPixelFormatType_32BGRA
    let videoRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    guard bgra || videoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return nil }
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    let base = bgra ? CVPixelBufferGetBaseAddress(buffer) : CVPixelBufferGetBaseAddressOfPlane(buffer, 0)
    let sourceWidth = bgra ? CVPixelBufferGetWidth(buffer) : CVPixelBufferGetWidthOfPlane(buffer, 0)
    let sourceHeight = bgra ? CVPixelBufferGetHeight(buffer) : CVPixelBufferGetHeightOfPlane(buffer, 0)
    guard let base, sourceWidth > 8, sourceHeight > 8 else {
      CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
      return nil
    }
    self.buffer = buffer
    self.pixels = UnsafePointer(base.assumingMemoryBound(to: UInt8.self))
    self.stride = bgra ? CVPixelBufferGetBytesPerRow(buffer) : CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    self.sourceWidth = sourceWidth
    self.sourceHeight = sourceHeight
    self.bgra = bgra
    self.videoRange = videoRange
    self.width = min(width, sourceWidth)
    self.height = min(height, sourceHeight)
  }

  func close() {
    CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
  }

  /// The source pixel nearest the centre of grid cell (x, y).
  func luma(_ x: Int, _ y: Int) -> Int {
    let sx = min(sourceWidth - 1, (2 * x + 1) * sourceWidth / (2 * width))
    let sy = min(sourceHeight - 1, (2 * y + 1) * sourceHeight / (2 * height))
    if bgra {
      let p = pixels + sy * stride + sx * 4
      return (Int(p[2]) * 77 + Int(p[1]) * 150 + Int(p[0]) * 29) >> 8
    }
    let value = Int(pixels[sy * stride + sx])
    return videoRange ? max(0, min(255, (value - 16) * 255 / 219)) : value
  }
}
