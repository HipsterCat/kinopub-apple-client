//
//  FallbackRemoteImage.swift
//  PiraticUI
//
//  Tries URLs in order (wide → big → poster) and keeps the first that returns image
//  bytes. The fallback chain is ours — no image library models "try these in order" —
//  but each attempt goes through the shared `Artwork` pipeline, so a candidate that
//  already failed or already loaded is answered from cache instead of refetched.
//
//  A lower rung on screen is never final. The rungs above it are asked again — at
//  once when the view comes back with a remembered lower winner, then a few times while
//  it stays up — and the first that loads crossfades in. Only a 404 / 410 counts as
//  "not there" (and is not asked again for two minutes); a timeout or a dropped
//  transfer does not. A worker still that failed once used to leave the series backdrop
//  on every episode card, and kino.pub's wide on the hero, until a picture edit changed
//  the URLs (Sasha, 2026-12-02, Майор Мырза).
//

import SwiftUI
import OSLog
import Nuke

private let artLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Piratic", category: "Artwork")

/// Loads the first URL that returns image bytes. Used by Home banners where
/// catalogue `/wide/` derivations often 404 while `big` still paints.
public struct FallbackRemoteImage: View {
  private let urls: [URL]
  private let contentMode: ContentMode
  /// Drawn box in points. `.zero` waits for a layout measurement so a hero that
  /// did not pass a size still decodes at the frame, not at full source.
  private let size: CGSize
  /// Decode crop. Heroes pass ``Artwork/ResizeMode/fillTop`` so the still keeps its
  /// top (Sasha, 2026-11-26); shelves keep the default centre ``fill``.
  private let resizeMode: Artwork.ResizeMode
  private let keepsImageWhileReloading: Bool
  private let paintsFromMemory: Bool
  private let fadesInFetched: Bool
  private let onLoaded: (() -> Void)?
  private let onFailed: (() -> Void)?
  /// The bitmap of each picture it shows, for a caller reading how light it is
  /// (`ArtworkLuminance`).
  private let onImage: ((CGImage) -> Void)?
  @State private var image: Image?
  /// The candidate `image` came from. Keyed on, so a better rung replacing a lower one
  /// crossfades instead of cutting.
  @State private var shownURL: URL?
  @State private var measured: CGSize = .zero

  /// `paintsFromMemory` draws the cached candidate immediately and swaps later decodes atomically.
  /// `fadesInFetched` (with `paintsFromMemory`): a picture that had to be fetched still
  /// fades in over nothing — only the one already in memory paints at once.
  /// `onFailed`: every candidate failed, or there was none.
  public init(urls: [URL], contentMode: ContentMode = .fill,
              size: CGSize = .zero,
              resizeMode: Artwork.ResizeMode = .fill,
              keepsImageWhileReloading: Bool = false,
              paintsFromMemory: Bool = false,
              fadesInFetched: Bool = false,
              onLoaded: (() -> Void)? = nil, onFailed: (() -> Void)? = nil,
              onImage: ((CGImage) -> Void)? = nil) {
    self.urls = urls
    self.contentMode = contentMode
    self.size = size
    self.resizeMode = resizeMode
    self.keepsImageWhileReloading = keepsImageWhileReloading
    self.paintsFromMemory = paintsFromMemory
    self.fadesInFetched = fadesInFetched
    self.onLoaded = onLoaded
    self.onFailed = onFailed
    self.onImage = onImage
  }

  private func report(_ picture: PlatformImage) {
    guard let onImage, let bitmap = ArtworkLuminance.cgImage(of: picture) else { return }
    onImage(bitmap)
  }

  public var body: some View {
    ZStack {
      if let image = image ?? (paintsFromMemory ? cachedImage : nil) {
        image
          .resizable()
          .aspectRatio(contentMode: contentMode)
          .transition(.opacity)
          .id(shownURL)
      } else {
          Color.clear
      }
    }
    .background {
      // Measured only when the caller gave no size: a geometry observer per picture is a
      // layout callback per cover on every scroll step (fanned collection cards hold three).
      if size == .zero {
        Color.clear
          .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
            if measured != newSize && newSize.width > 1 && newSize.height > 1 {
              measured = newSize
            }
          }
      }
    }
    .task(id: taskKey) {
      await load()
    }
  }

  private var decodeSize: CGSize { size != .zero ? size : measured }

  private var taskKey: String {
    "\(listKey)#\(Int(decodeSize.width))x\(Int(decodeSize.height))#\(resizeMode)"
  }

  /// How a picture that had to be fetched comes in. One from the memory cache paints on
  /// the first frame instead — fading in art that is already there reads as a flicker.
  public static let fadeIn = Animation.easeInOut(duration: 0.5)

  /// The candidate that painted last time, per candidate list: a view rebuilt on coming
  /// back to a page paints it from the memory cache on the first frame, instead of
  /// starting over at a first candidate that failed (and briefly showing nothing).
  @MainActor private static let winners: NSCache<NSString, NSURL> = {
    let cache = NSCache<NSString, NSURL>()
    cache.countLimit = 512
    return cache
  }()

  private var listKey: String { urls.map(\.absoluteString).joined(separator: "|") }

  /// Whether a view for these candidates at this size would paint from memory on its first
  /// pass (`paintsFromMemory`): the candidate that painted last time, else the first one,
  /// is decoded at this size. Lets a caller skip building a stand-in that would be dropped
  /// a frame later.
  @MainActor
  public static func hasCachedImage(urls: [URL], size: CGSize, resizeMode: Artwork.ResizeMode = .fill) -> Bool {
    guard size.width > 1, size.height > 1 else { return false }
    let key = urls.map(\.absoluteString).joined(separator: "|") as NSString
    guard let url = (winners.object(forKey: key) as URL?) ?? urls.first else { return false }
    return Artwork.cachedImage(for: url, size: size, mode: resizeMode) != nil
  }

  @MainActor
  private var cachedURL: URL? {
    (Self.winners.object(forKey: listKey as NSString) as URL?) ?? urls.first
  }

  @MainActor
  private var cachedImage: Image? {
    guard let cachedURL, decodeSize.width > 1, decodeSize.height > 1 else { return nil }
    return Artwork.cachedImage(for: cachedURL, size: decodeSize, mode: resizeMode).map(Image.init(platformImage:))
  }

  @MainActor
  private func load() async {
#if DEBUG
    // `-debug.artwork.hold YES`: no picture ever arrives, so the stand-ins under them
    // (grey plate or the picture's colours) can be looked at and captured.
    if UserDefaults.standard.bool(forKey: "debug.artwork.hold") { return }
#endif
    let box = decodeSize
    guard box.width > 1, box.height > 1 else { return }
    let key = listKey as NSString
    if let known = cachedURL, let cached = Artwork.cachedImage(for: known, size: box, mode: resizeMode) {
      Artwork.noteDisplayed(cached, url: known, size: box)
      image = Image(platformImage: cached)
      shownURL = known
      report(cached)
      onLoaded?()
      // A remembered lower rung paints at once; the ones above it are asked again now.
      let rung = urls.firstIndex(of: known) ?? 0
      if rung > 0 { await upgrade(below: rung, key: key, box: box, retryNow: true) }
      return
    }
    if !keepsImageWhileReloading && !paintsFromMemory { image = nil }

    guard !urls.isEmpty else {
      artLog.debug("FallbackRemoteImage: no candidate URLs")
      onFailed?()
      return
    }

    // Whether something was on screen before the fetch: read now, because a fetched
    // picture is in the memory cache by the time it is returned, and `cachedImage` would
    // then always say yes and skip the fade.
    let paintedBeforeFetch = image != nil || cachedImage != nil
    for (rung, url) in urls.enumerated() {
      if Task.isCancelled { return }
      do {
        let loaded = try await Artwork.image(for: url, size: box, mode: resizeMode)
        guard !Task.isCancelled else { return }
        Artwork.noteDisplayed(loaded, url: url, size: box)
        let fades = !keepsImageWhileReloading
          && (!paintsFromMemory || (fadesInFetched && !paintedBeforeFetch))
        if !fades {
          image = Image(platformImage: loaded)
          shownURL = url
        } else {
          withAnimation(Self.fadeIn) {
            image = Image(platformImage: loaded)
            shownURL = url
          }
        }
        Self.winners.setObject(url as NSURL, forKey: key)
        report(loaded)
        onLoaded?()
        artLog.debug("art OK \(url.absoluteString, privacy: .public)")
        #if DEBUG
        print("[Artwork] OK \(url.absoluteString)")
        #endif
        if rung > 0 { await upgrade(below: rung, key: key, box: box, retryNow: false) }
        return
      } catch {
        if Task.isCancelled { return }
        if Artwork.isDefinitiveMiss(error) { Self.noteMiss(url) }
        // A 404 on a `/wide/` derivation is the normal case this view exists for, not
        // an incident — the next candidate usually paints.
        artLog.debug("art error \(url.absoluteString, privacy: .public): \(error.localizedDescription, privacy: .public)")
        #if DEBUG
        print("[Artwork] fail \(url.absoluteString) — \(error.localizedDescription)")
        #endif
      }
    }

    if Task.isCancelled { return }
    onFailed?()
    artLog.debug("FallbackRemoteImage: all candidates failed (\(urls.count))")
    #if DEBUG
    print("[Artwork] exhausted \(urls.count) candidates")
    #endif
    await upgrade(below: urls.count, key: key, box: box, retryNow: false)
  }

  /// Seconds between the later asks for rungs above the one on screen, while the view
  /// stays up. Three asks over about forty seconds: enough for a cold worker answer or
  /// a slow CDN, few enough that a rail of cards does not keep the network busy.
  static let retryDelays: [Double] = [3, 10, 30]

  /// Asks the candidates above `rung` again and crossfades the first that loads over the
  /// lower one (or over nothing, when every candidate failed). Skips one that answered
  /// 404 / 410 a moment ago.
  @MainActor
  private func upgrade(below rung: Int, key: NSString, box: CGSize, retryNow: Bool) async {
    let delays = (retryNow ? [0] : []) + Self.retryDelays
    for delay in delays {
      if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
      if Task.isCancelled { return }
      let better = urls.prefix(rung).filter { !Self.missedRecently($0) }
      guard !better.isEmpty else { return }
      for url in better {
        if Task.isCancelled { return }
        do {
          let loaded = try await Artwork.image(for: url, size: box, mode: resizeMode)
          guard !Task.isCancelled else { return }
          Artwork.noteDisplayed(loaded, url: url, size: box)
          withAnimation(Self.fadeIn) {
            image = Image(platformImage: loaded)
            shownURL = url
          }
          Self.winners.setObject(url as NSURL, forKey: key)
          report(loaded)
          onLoaded?()
          artLog.debug("art upgraded \(url.absoluteString, privacy: .public)")
          #if DEBUG
          print("[Artwork] upgraded \(url.absoluteString)")
          #endif
          return
        } catch {
          if Task.isCancelled { return }
          if Artwork.isDefinitiveMiss(error) { Self.noteMiss(url) }
        }
      }
    }
  }

  /// How long a 404 / 410 keeps a candidate from being asked again by a view that
  /// already shows a lower rung. Short: the worker also answers 404 while a cold title
  /// is still resolving, and a new episode's still appears on TMDB within the hour.
  static let missMemory: TimeInterval = 2 * 60

  @MainActor private static var misses: [URL: Date] = [:]

  @MainActor
  private static func noteMiss(_ url: URL) {
    if misses.count > 2_000 { misses.removeAll(keepingCapacity: true) }
    misses[url] = Date()
  }

  @MainActor
  private static func missedRecently(_ url: URL) -> Bool {
    guard let at = misses[url] else { return false }
    return Date().timeIntervalSince(at) < missMemory
  }
}
