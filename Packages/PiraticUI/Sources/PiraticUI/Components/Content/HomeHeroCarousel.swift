import Foundation
#if !os(tvOS)
//
//  HomeHeroCarousel.swift
//  PiraticUI
//
//  The Home hero on iOS, iPadOS and macOS: the tvOS carousel (`TVPageHero.swift`) in
//  SwiftUI — the same titles, logo, line, plot, Play and Bookmarks (Details and Next
//  are tvOS-only: here the picture opens the title and the edge arrows page) and
//  the same 8 s turn — laid out the way the Apple TV app lays its hero out on each
//  device. Wide (iPad, Mac): the words low on the leading margin, as on the TV. Phone:
//  one centred column over the foot of the picture.
//
//  The paging scroll view handles gestures and snapping. One stationary backdrop and
//  one stationary block of controls show the settled title. Three laps let paging
//  wrap continuously; settling on an outer lap recentres on the equivalent slot.
//
//  The picture is forced dark, like everything the Apple TV app draws over a title's
//  picture, and ends on a hard edge: the page under it keeps the system appearance.
//

import PiraticLogging
import PiraticMetadata
import AVFoundation
import SwiftUI

public extension EnvironmentValues {
  /// Banner Play is preparing this card. The carousel holds its page meanwhile.
  @Entry var heroPendingPlayID: Int? = nil
}
#if os(macOS)
import AppKit
#endif

public struct HomeHeroCarousel: View {
  private let hero: HomeHero
  private let size: CGSize
  private let topBleed: CGFloat
  private let sideInset: CGFloat
  private let isCompact: Bool
  /// The window's shorter side, which the iPad sizes the wide logo by (`markBox`).
  private let logoBasis: CGFloat?
  private let onPlay: (MediaCard) -> Void
  private let onWarmPlay: ((MediaCard) -> Void)?
  private let onDetails: (MediaCard) -> Void
  private let bookmarkEntries: ((MediaCard) -> [MediaCardContextEntry])?
  /// In Bookmarks' place while no source is connected: «Подключить источник».
  private let connect: (label: String, action: () -> Void)?
  private let isActive: Bool
  @Binding private var shownIndex: Int
  @Environment(\.heroStepRequest) private var heroStepRequest
  @Environment(\.heroPendingPlayID) private var pendingPlayID
  @State private var didWarmPlay = false
  /// The trailer that plays over the settled title's picture (`HeroVideoSource`).
  @Environment(\.heroVideo) private var heroVideo
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The page's side margins where it measured them (`PageMargins`).
  @Environment(\.pageMargins) private var pageMargins
#if os(macOS)
  /// The page's rubber band at its top, for the picture to fill (`HeroStretchEffect`).
  @Environment(\.heroStretch) private var heroStretch
#endif

  /// What the pager is laid out in: a change of either can leave it off its page.
  private struct PagerFrame: Equatable {
    var width: CGFloat
    var inset: CGFloat
  }

  /// One page: which title, on which lap of the three.
  struct Slot: Hashable, Sendable {
    var lap: Int
    var index: Int
  }

  /// The page the hero rests on — the source of truth; the scroll view is told.
  @State private var current: Slot
  @State private var displayedIndex: Int
  /// The title the words block draws. It changes only while the words are faded out, so
  /// the old logo is never drawn over the new picture (a removal transition did exactly
  /// that: the leaving block faded back in to full opacity while it faded out, Sasha's
  /// recording 2026-11-28).
  @State private var wordsIndex: Int
  /// The title whose picture the backdrop shows or is dissolving to. The words of a title
  /// come up only with its own picture, as in the Apple TV app.
  @State private var artworkID: Int?
  @State private var dwellReset = 0
  @State private var scroll: ScrollPosition
  /// The scroll reading changes only when the nearest page or alignment changes.
  @State private var pager = HeroPager()
  @State private var isPresented = false
  @State private var isVisibleInPage = true
  @State private var isScrolling = false
  /// A finger (or trackpad) on the pager: tracking, interacting or decelerating. A turn
  /// the code makes scrolls in the `.animating` phase, which may never report `.idle`
  /// when the window is not drawn (a locked screen held the hero for good, trace
  /// 2026-11-04), so only a hand on it holds the clock and the next step.
  @State private var isDragging = false
  /// A hand drives the pager, from its first touch until the scroll is idle — through
  /// the release and the snap onto a page. The pictures and words follow the scroll
  /// position meanwhile (`HeroPager.position`), not a timed dissolve. A plain vertical
  /// scroll over the hero reports the same phases with the pager standing on its page,
  /// so it changes nothing on screen (the words vanished on every scroll down before,
  /// Sasha 2026-12-05).
  @State private var isHandDriven = false
  /// Under a hand, the page whose words show: the nearest one. Its title's words are put
  /// in at the turn's midpoint, where both titles' words are faded out, and come in
  /// with the scroll — not after it stops (Sasha, 2026-12-05).
  @State private var handWordsSlot: Int?
  /// The last turn was a hand's: its picture is already in, so the words come in at once.
  @State private var handTurned = false
  @State private var isMenuOpen = false
  @State private var isHovered = false
  /// A turn the code animates is on its way; the scroll may report no phase for it.
  @State private var isTurning = false
  /// Which code turn is the latest: an older one's completion, cut off by a resize or a
  /// newer turn, must not settle the pager back on the page it was leaving.
  @State private var turnID = 0
  /// Bumped when a window resize settles with the pager still off its page: it is built
  /// afresh on the current page. After a burst of resizes the Mac's scroll view stayed
  /// half a page off and ignored every `scrollTo`, while the dots went on turning.
  @State private var generation = 0
  @Environment(\.scenePhase) private var scenePhase
#if os(macOS)
  /// A sheet over the window (What's New): the hero holds still under it, as on the TV
  /// (Sasha, 2026-11-04). Also a window not on screen at all (minimised, another Space,
  /// the screen locked). A window merely not key, behind another app or beside another
  /// window, is still seen and keeps turning.
  @State private var isWindowHeld = false
#endif

  /// - Parameters:
  ///   - size: the hero's frame — the page's width, and the height the page gives it.
  ///   - topBleed: how far the picture runs on above the frame, under the navigation
  ///     bar or window toolbar (their safe-area inset). The words stay inside the frame.
  ///   - sideInset: the page's leading margin, so the words start where the rows do.
  ///   - isCompact: the phone's centred column instead of the leading one.
  ///   - logoBasis: the window's shorter side; the iPad's wide logo box is a share of it.
  ///   - isActive: the page is the one on screen — its tab selected and nothing pushed
  ///     over it. A Mac keeps the page under a pushed one alive and "appeared".
  ///   - shownIndex: the title on screen, owned by the page, so back from a pushed page
  ///     the hero is on the title it was left on even if this view was rebuilt.
  public init(hero: HomeHero,
              size: CGSize,
              topBleed: CGFloat = 0,
              sideInset: CGFloat,
              isCompact: Bool,
              logoBasis: CGFloat? = nil,
              onPlay: @escaping (MediaCard) -> Void,
              onWarmPlay: ((MediaCard) -> Void)? = nil,
              onDetails: @escaping (MediaCard) -> Void,
              bookmarkEntries: ((MediaCard) -> [MediaCardContextEntry])? = nil,
              connect: (label: String, action: () -> Void)? = nil,
              isActive: Bool = true,
              shownIndex: Binding<Int> = .constant(0)) {
    self.hero = hero
    self.size = size
    self.topBleed = topBleed
    self.sideInset = sideInset
    self.isCompact = isCompact
    self.logoBasis = logoBasis
    self.onPlay = onPlay
    self.onWarmPlay = onWarmPlay
    self.onDetails = onDetails
    self.bookmarkEntries = bookmarkEntries
    self.connect = connect
    self.isActive = isActive
    _shownIndex = shownIndex
    let start = shownIndex.wrappedValue
    let slot = Slot(lap: 0, index: hero.features.indices.contains(start) ? start : 0)
    _current = State(initialValue: slot)
    _displayedIndex = State(initialValue: slot.index)
    _wordsIndex = State(initialValue: slot.index)
    _scroll = State(initialValue: ScrollPosition(id: slot))
  }

  /// The hero's height under the bars for a page `width` wide on a `screen` tall
  /// screen, the bars' `topBleed` above it. Mac: the picture, toolbar strip included,
  /// is always 16:9 of its own width (the window's, less the sidebar), whatever the window's height (Sasha,
  /// 2026-10-30). iPad full-bleed: a 16:9 picture as long as it leaves a fifth of the
  /// screen. iPad with an overlaying sidebar (`contentWidth` noticeably narrower than
  /// `width`): a tighter 4:3 of the content column — Apple TV app framing, so the
  /// subject stays in the visible column instead of a soft full-bleed crop under the
  /// sidebar (Sasha, 2026-11-26). Phone portrait: a 16:10 still under the bars and room
  /// under it for the words, at most 70% of the screen. Phone landscape: fill the short
  /// edge (whole height) — a wide 16:10 strip was too short and centre-cropped heads
  /// (Sasha, 2026-11-26).
  public static func height(width: CGFloat, topBleed: CGFloat, screen: CGFloat,
                            isCompact: Bool, contentWidth: CGFloat? = nil) -> CGFloat {
#if os(macOS)
    let picture = width * 9 / 16
#else
    let picture: CGFloat
    if isCompact {
      if width >= screen {
        // Landscape: the banner is the phone's height, top-cropped (not a short strip).
        picture = screen
      } else {
        picture = min(topBleed + stillHeight(width: width) * Metrics.compactStillsTall, screen * 0.7)
      }
    } else {
      // 16:9 of the column the banner is seen in — beside an overlaying sidebar, the
      // part of the page it leaves — up to `wideScreenShare` of the screen, so the next
      // row's header stays in view. Measured on the Apple TV app on an 11" iPad, sidebar
      // open: 914 pt column, 515 pt banner; sidebar hidden: 1194 × 646 of 834 (Sasha's
      // screenshots, 2026-12-09). The 4:3 of the column it was before ran taller than
      // Apple's and still came out short under the inline-large bar.
      let column = contentWidth.map { $0 > 0 ? min($0, width) : width } ?? width
      picture = min(column * 9 / 16, screen * Metrics.wideScreenShare)
    }
#endif
    return max(picture - topBleed, 0).rounded()
  }

#if os(macOS)
  /// The Mac banner's picture box, toolbar strip included — the size its picture is
  /// decoded at. The title page decodes its backdrop at the same box, so a title opened
  /// from the banner paints the banner's own decode from the first frame (2026-12-01).
  public static func macPictureSize(width: CGFloat, topBleed: CGFloat) -> CGSize {
    CGSize(width: width,
           height: height(width: width, topBleed: topBleed, screen: 0, isCompact: false) + topBleed)
  }
#endif

  /// The wide banner's logo box: 40 % × 8.5 % of the hero's width. The Mac title page
  /// uses the same box, so a logo opened from the banner keeps its size (2026-12-01).
  public static func wideLogoBox(width: CGFloat) -> CGSize {
    CGSize(width: (width * 0.4).rounded(), height: (width * 0.085).rounded())
  }

#if os(macOS)
  /// The width a Mac hero was last laid out at: the banner's, then each title page's band.
  /// A title page measures its band only after its first frame, and on that frame it
  /// sized the logo by a fixed 440 × 120 box — a logo opened from a 980 pt banner came
  /// in 440 pt wide and shrank to the banner's 392 the next frame (Sasha, 2026-12-10).
  /// The page starts from this width instead; its own measure still corrects it.
  @MainActor public static var lastWidth: CGFloat = 0
#endif

  /// The iPad banner's logo box: 30 % × 10 % of the window's shorter side. The Apple TV
  /// app keeps its banner logo about 255 pt wide on an 11" iPad (834 pt short side)
  /// with the sidebar open or hidden, landscape or portrait — the same box whatever the
  /// column; a share of the hero's width drew it 420 × 100 pt (Sasha, 2026-12-09).
  static func padLogoBox(shortSide: CGFloat) -> CGSize {
    CGSize(width: (shortSide * 0.3).rounded(), height: (shortSide * 0.1).rounded())
  }

  /// The phone's still: 16:10 of the width.
  static func stillHeight(width: CGFloat) -> CGFloat { (width * 10 / 16).rounded() }

  private var features: [HomeHeroFeature] { hero.features }

  private var slots: [Slot] {
    let laps = features.count > 1 ? [-1, 0, 1] : [0]
    return laps.flatMap { lap in features.indices.map { Slot(lap: lap, index: $0) } }
  }

  private var currentIndex: Int {
    min(displayedIndex, max(features.count - 1, 0))
  }

  /// The tvOS rule: titles turn on their own only while someone can see the hero — not
  /// under a pushed page, another tab or the player, not scrolled away, not while a
  /// finger is turning it or its Bookmarks menu is open. Not paused under the pointer:
  /// on a Mac the hero is most of the window, and the pointer is nearly always on it.
  private var advances: Bool {
    features.count > 1 && isActive && isPresented && isVisibleInPage && scenePhase == .active
      && !isPaging && !isMenuOpen && isWindowKey && !isHeldByVideo && pendingPlayID == nil
  }

  /// The settled title's trailer is coming or playing: the banner waits for it, and
  /// turns once it has ended (the picture back, the rest of the dwell).
  private var isHeldByVideo: Bool {
    guard let held = heroVideo?.holdingID, features.indices.contains(currentIndex) else { return false }
    return held == features[currentIndex].card.id
  }

  /// The settled title's trailer while it plays: the dots' running capsule follows it,
  /// as the Apple TV app's does, instead of standing still until it ends.
  private var currentVideoPlayer: AVPlayer? {
    guard let playing = heroVideo?.playing, features.indices.contains(currentIndex),
          playing.cardID == features[currentIndex].card.id else { return nil }
    return playing.player
  }

  /// The title whose trailer may play: the same conditions as turning on its own, and
  /// its words standing over its own picture. Nil whenever nothing may play.
  private var videoCandidate: Int? {
    guard isActive, isPresented, isVisibleInPage, scenePhase == .active, !isPaging,
          !isMenuOpen, isWindowKey, wordsVisible, features.indices.contains(currentIndex) else { return nil }
    let card = features[currentIndex].card
    // A guest's TMDB titles have negative stand-in ids; they have trailers too.
    return card.id != 0 ? card.id : nil
  }

  private var warmingCandidate: Int? { pendingPlayID == nil ? videoCandidate : nil }

  /// The words stand only over their own title's picture and only while nothing turns.
  /// Under a hand they stay, and `HeroWordsHandFade` fades them with the scroll.
  private var wordsVisible: Bool {
    if isHandDriven { return features.indices.contains(wordsIndex) }
    guard !isCodePaging, wordsIndex == currentIndex, features.indices.contains(currentIndex) else {
      return false
    }
    return artworkID == features[currentIndex].card.id
  }

  private var isPaging: Bool {
    isScrolling || isTurning || current.index != displayedIndex
  }

  /// A turn not under a hand: a code turn on its way, or the scroll animating one.
  private var isCodePaging: Bool {
    (isScrolling && !isHandDriven) || isTurning || current.index != displayedIndex
  }

  /// How far off its page (in pages) the hand has taken the pager when the words are gone.
  static let handWordsGone: CGFloat = 0.4

  private var isWindowKey: Bool {
#if os(macOS)
    !isWindowHeld
#else
    true
#endif
  }

  public var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 0) {
        ForEach(slots, id: \.self) { _ in
          Color.clear
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onTapGesture {
              guard !isPaging, features.indices.contains(currentIndex) else { return }
              let card = features[currentIndex].card
              if card.isHeroTitle { onDetails(card) }
            }
        }
      }
      .scrollTargetLayout()
    }
    .id(generation)
#if os(macOS)
    .onChange(of: size.width, initial: true) { _, width in
      if width > 0 { Self.lastWidth = width }
    }
#endif
    .scrollIndicators(.hidden)
    .scrollTargetBehavior(HeroOnePagePaging(isLimited: isHandDriven))
    .scrollPosition($scroll)
    .onScrollGeometryChange(for: HeroPager.Reading.self) { geometry in
      HeroPager.Reading(geometry)
    } action: { old, new in
      pager.reading = new
      if !isScrolling, new.isAtRest, slots.indices.contains(new.page),
         slots[new.page] == current, current.index != displayedIndex {
        displayedIndex = current.index
      }
      if new.page != old.page {
        PerfSignpost.noteHeroPage(from: old.page, to: new.page)
      }
      // The dwell starts again only when a hand really moves the pager off its page.
      if isHandDriven, old.isAtRest, !new.isAtRest { dwellReset += 1 }
    }
    // Every frame the pager moves: only `pager.position` and, when it changes, the pair of
    // pages a hand is between. Nothing reads the position off a hand.
    .onScrollGeometryChange(for: CGFloat.self) { geometry in
      HeroPager.position(geometry)
    } action: { _, position in
      pager.position = position
      guard isHandDriven else { return }
      followHand(position)
    }
    .onScrollPhaseChange { _, phase in
      heroLog("scroll phase \(phase)")
      isScrolling = phase != .idle
      let dragging = phase != .idle && phase != .animating
      isDragging = dragging
      if dragging && !isHandDriven {
        isHandDriven = true
        followHand(pager.position)
      }
      if phase == .idle {
        isTurning = false
        PerfSignpost.endHeroPage("idle")
        // Off the hand before settling: the jump back onto the middle lap must not be
        // held to one page by `HeroOnePagePaging`.
        let wasHandDriven = isHandDriven
        isHandDriven = false
        settle()
        if wasHandDriven { endHand() }
      }
    }
    .frame(width: size.width, height: size.height)
    .background(alignment: .bottom) {
      if features.indices.contains(currentIndex) {
        HeroArtworkTransition(features: features, slots: slots, pager: pager,
                              settledIndex: currentIndex, isPaging: isPaging,
                              presentedID: $artworkID,
                              width: size.width, height: size.height + topBleed,
                              topBleed: topBleed, isCompact: isCompact,
                              video: heroVideo?.playing)
#if os(macOS)
          .modifier(HeroStretchEffect(stretch: heroStretch, height: size.height + topBleed))
#endif
          .allowsHitTesting(false)
      }
    }
    .overlay(alignment: isCompact ? .bottom : .bottomLeading) {
      // One block, never swapped while it shows: out fast as the turn starts, the next
      // title's words put in while it is invisible, in again over the last part of the
      // picture's dissolve — the Apple TV app's order (its recording, 2026-11-28).
      if features.indices.contains(wordsIndex) {
        // Only the opacity is animated: the content put in while hidden must not
        // cross-fade with the content it replaces.
        wordsBlock(features[wordsIndex])
          .animation(reduceMotion ? nil : (wordsVisible ? (handTurned ? Self.wordsInAfterHand : Self.wordsIn) : Self.wordsOut)) {
            $0.opacity(wordsVisible ? 1 : 0)
          }
          .modifier(HeroWordsHandFade(pager: pager, page: handWordsPage))
          .allowsHitTesting(wordsVisible && pager.reading.isAtRest)
          .accessibilityHidden(!wordsVisible)
      }
    }
    .overlay(alignment: .bottom) {
      if features.count > 1 {
        HomeHeroPageDots(count: features.count,
                         current: currentIndex,
                         pager: pager,
                         slots: slots,
                         advances: advances,
                         dwellReset: dwellReset,
                         dwell: Self.dwell,
                         video: currentVideoPlayer,
                         onAdvance: {
                           if pendingPlayID == nil { step(1, animated: false) }
                         },
                         onSelect: { go(to: $0) })
          .padding(.bottom, Metrics.dotsBottom)
          // Centred in the part of the banner that is seen: the iPad's sidebar covers
          // its leading edge, and the Apple TV app centres them beside it (Sasha, 2026-12-09).
          .padding(.leading, pageMargins?.coveredLeading ?? 0)
          .padding(.trailing, pageMargins?.coveredTrailing ?? 0)
      }
    }
#if os(macOS) || os(iOS) || os(visionOS)
    .overlay { pagingArrows }
    .onHover { isHovered = $0 }
#endif
    .environment(\.colorScheme, .dark)
#if os(macOS)
    .background(WindowSheetProbe(isWindowHeld: $isWindowHeld))
#endif
    .onScrollVisibilityChange(threshold: 0.5) { isVisibleInPage = $0 }
    .onAppear {
      isPresented = true
      snap()
    }
    .onDisappear {
      isPresented = false
      heroVideo?.want(nil)
    }
    .onChange(of: videoCandidate, initial: true) { _, card in
      heroVideo?.want(card)
    }
    // A window resized, or a page pushed and popped, can leave the pager between two
    // pages: the old offset in a new page width, or a turn cut off on its way.
    // Only when that left it off its page: at launch the width settles while the pager
    // already sits where it was built, and moving it onto its own page there scrolled it
    // inside the scroll's own update (`<OnScrollGeometryChange Modifier> tried to update
    // multiple times per frame`, Sasha's Mac launch log 2026-11-23).
    // A new width (a resize, or the page settling beside the Mac's sidebar at launch,
    // 1136 → 1060 pt) leaves the pager off its page. Put back once that layout is done,
    // not inside it: a scroll from `onChange(of: size.width)` moved the scroll's geometry
    // a second time in the frame that changed it (`OnScrollGeometryChange tried to update
    // multiple times per frame`, Sasha's Mac launch log 2026-11-23).
    //
    // A new leading inset does the same: the Mac's sidebar comes in at launch (inset
    // 0 → 144 → 220 pt) after the width has settled, and the scroll view corrects its
    // offset for it twice inside one layout. The last correction can be lost to the
    // geometry observer, which then reports the page at rest while it is drawn 220 pt
    // aside: the first slide kept a white strip until the first turn (Sasha, 2026-11-24).
    // So the re-snap is unconditional — a scroll to where the reading says it already
    // is, outside the layout pass, which costs nothing when it is true.
    .task(id: PagerFrame(width: size.width, inset: pager.reading.inset)) {
      await Task.yield()
      guard !Task.isCancelled, size.width > 0 else { return }
#if os(iOS) || os(visionOS)
      if !isCompact {
        snap()
        return
      }
#endif
      if !isScrolling, !isTurning { move(to: current, animated: false) }
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled else { return }
      // Built afresh only when the scroll view stayed off its page after the re-snap
      // (a burst of resizes did that): a rebuild reloads every picture.
      guard !pager.reading.isAtRest else { return }
      isScrolling = false
      isDragging = false
      isTurning = false
      scroll = ScrollPosition(id: current)
      generation += 1
    }
    // Only when it is off its page. Told to scroll where it already was, on every push
    // and pop, the pager laid its pages out again inside the navigation transition, and
    // their glass buttons updated twice in that frame (`glassEffect() tried to update
    // multiple times per frame`, Sasha's device log 2026-11-22: `move to 0:0` on each).
    // A turn cut off by the push still is put back, whatever phase it last reported.
    .onChange(of: isActive) {
      if !isActive { didWarmPlay = false }
      guard !isOnCurrentPage else { return }
      move(to: current, animated: false)
    }
    .task(id: warmingCandidate) {
      guard let candidate = warmingCandidate, let onWarmPlay, !didWarmPlay,
            let card = features.first(where: { $0.card.id == candidate })?.card else { return }
      do {
        try await Task.sleep(for: .seconds(3))
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      didWarmPlay = true
      onWarmPlay(card)
    }
    .onChange(of: advances) { _, now in
      heroLog("advances=\(now) active=\(isActive) presented=\(isPresented) visible=\(isVisibleInPage) scene=\(scenePhase == .active) dragging=\(isDragging) turning=\(isTurning) menu=\(isMenuOpen) key=\(isWindowKey)")
    }
    // Left / Right from the keyboard while the page holds focus (Mac sidebar shell).
    .onChange(of: heroStepRequest) { _, request in
      // A rail under the pointer pages itself instead (`PointerRail`).
#if os(macOS) || os(iOS) || os(visionOS)
      guard PointerRail.current == nil else { return }
#endif
      if let request { step(request.delta) }
    }
    .onChange(of: displayedIndex) { _, index in
      if index != shownIndex { shownIndex = index }
    }
    // The next title's words go in once the old ones have faded out — at once after a
    // hand's turn, which faded them out on its way.
    .task(id: currentIndex) {
      guard wordsIndex != currentIndex else { return }
      if !reduceMotion, !handTurned { try? await Task.sleep(for: .seconds(Self.wordsOutDuration)) }
      guard !Task.isCancelled else { return }
      wordsIndex = currentIndex
    }
    .onChange(of: current.index) { _, index in
      HomeHeroWarmup.warm(features, around: index, backdropSize: warmupBackdropSize)
    }
    .onChange(of: features.map(\.card.id), initial: true) {
      HomeHeroWarmup.warm(features, around: current.index, backdropSize: warmupBackdropSize)
    }
    .onChange(of: features.count) { _, count in
      // The banner set is topped up or trimmed: keep a title that still exists.
      if current.index >= count { move(to: Slot(lap: 0, index: 0), animated: false) }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("piratic.hero")
  }

  /// Same box `HeroPagePicture` / `CompactHeroPicture` decode into, so warmup hits the
  /// memory cache on the first paint of a neighbour.
  private var warmupBackdropSize: CGSize {
    HeroPagePicture.decodeSize(width: size.width, height: size.height + topBleed,
                            topBleed: topBleed, isCompact: isCompact)
  }

  /// How long one title stays before the next — tvOS's `TVPageHeroCarousel.dwell`.
  static let dwell: TimeInterval = 8

  /// The words' fades, from the Apple TV app on a Mac (its recording at 240 fps,
  /// 2026-11-28): out in about 0.15 s before the picture moves, in over the last part
  /// of its half-second dissolve.
  static let wordsOutDuration: TimeInterval = 0.15
  static let wordsOut = Animation.easeOut(duration: wordsOutDuration)
  static let wordsIn = Animation.easeOut(duration: 0.3).delay(0.3)
  /// After a hand's turn the picture is already in: the words need not wait for it.
  static let wordsInAfterHand = Animation.easeOut(duration: 0.3)

  // MARK: Paging

  /// One title over: +1 forward, -1 back, both wrapping onto the next lap.
  /// Not animated by default: the pages are clear tap targets, so a scrolled turn showed
  /// nothing but kept the words away for its whole ~0.8 s scroll (Sasha, 2026-11-28).
  /// The picture dissolves and the words follow it, whatever turned the page.
  private func step(_ delta: Int, animated: Bool = false) {
    // A turn already on its way finishes first: stepping from a `current` that has
    // moved ahead of the picture is what skipped a title.
    guard features.count > 1, !isPaging else {
      heroLog("step(\(delta)) dropped turning=\(isTurning) dragging=\(isDragging)")
      return
    }
    // A turn that ended on an outer lap is put back on the middle one when the scroll
    // reports idle (`settle`). Where it never does (a window not drawn), here.
    if current.lap != 0 { move(to: Slot(lap: 0, index: current.index), animated: false) }
    var next = Slot(lap: current.lap, index: current.index + delta)
    if next.index >= features.count {
      next = Slot(lap: current.lap + 1, index: 0)
    } else if next.index < 0 {
      next = Slot(lap: current.lap - 1, index: features.count - 1)
    }
    guard slots.contains(next) else { return }
    move(to: animated ? next : Slot(lap: 0, index: next.index), animated: animated)
  }

  /// A dot clicked: that title, on the lap the hero is on.
  private func go(to index: Int) {
    guard features.indices.contains(index), index != current.index else { return }
    move(to: Slot(lap: current.lap, index: index), animated: false)
  }

  private func move(to slot: Slot, animated: Bool) {
    current = slot
    handTurned = false
    turnID += 1
    let turn = turnID
    heroLog("move to \(slot.lap):\(slot.index) animated=\(animated) turn=\(turn)")
    if animated {
      isTurning = true
      withAnimation(.smooth(duration: 0.6)) {
        scroll.scrollTo(id: slot)
      } completion: {
        heroLog("turn \(turn) completed (latest \(turnID))")
        guard turn == turnID else { return }
        isTurning = false
        // Nothing more here. The completion comes in the same frame the scroll starts,
        // before the pages have moved: the scroll view runs the turn itself, past the
        // transaction this animation belongs to. Read back, the position sent the hero
        // back a title (trace 2026-11-04); a jump onto the middle lap from here cut
        // the turn past the last title short and scrolled back over every title to the
        // first (Sasha, 2026-11-22). The page the scroll comes to rest on is `settle`'s.
      }
    } else {
      isTurning = false
      displayedIndex = slot.index
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) { scroll.scrollTo(id: slot) }
    }
  }

  /// After a drag or a turn: the page the scroll stopped on becomes the current one,
  /// and one on an outer lap goes back to the same title in the middle one with nothing
  /// animated — the two pages look the same, so it does not show.
  private func settle() {
    // Before the scroll has reported where it is, the reading is the default page 0 —
    // the first page of the first lap — and the hero was sent onto a title it was never
    // on, then back (`move to 0:0` twice at launch).
    guard pager.reading.isMeasured else { return }
    let pages = slots
    if size.width > 0, !pages.isEmpty {
      let nearest = min(max(pager.page, 0), pages.count - 1)
      current = pages[nearest]
      displayedIndex = current.index
    }
    if current.lap != 0 {
      move(to: Slot(lap: 0, index: current.index), animated: false)
    } else {
      snap()
    }
  }

  /// The page whose words a hand is fading in and out. Nil off a hand.
  private var handWordsPage: Int? {
    guard isHandDriven else { return nil }
    return handWordsSlot
  }

  /// A frame under a hand: the pair of pages it is between, and the nearest page, whose
  /// words show. Each written only when it changes. The words swap at the midpoint,
  /// where `HeroWordsHandFade` has both titles' words at zero.
  private func followHand(_ position: CGFloat) {
    let span = HeroPager.span(at: position, pages: slots.count)
    if pager.hand != span { pager.hand = span }
    guard !slots.isEmpty else { return }
    let nearest = min(max(Int(position.rounded()), 0), slots.count - 1)
    guard nearest != handWordsSlot else { return }
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      handWordsSlot = nearest
      if wordsIndex != slots[nearest].index { wordsIndex = slots[nearest].index }
    }
  }

  /// The scroll is idle: the hand's turn is over. The words of the page it stopped on
  /// are already in.
  private func endHand() {
    pager.hand = nil
    handWordsSlot = nil
    handTurned = current.index != wordsIndex
  }

  /// The scroll is at rest exactly on the current page — or has not reported yet, in
  /// which case it is where it was built: on `current`.
  private var isOnCurrentPage: Bool {
    guard pager.reading.isMeasured, let at = slots.firstIndex(of: current) else { return true }
    return pager.page == at && pager.reading.isAtRest
  }

  /// Puts the scroll back exactly on the current page when it is not there.
  private func snap() {
    guard !isScrolling, !isTurning, !isOnCurrentPage else { return }
    move(to: current, animated: false)
  }

  // MARK: Page

  /// The words and buttons for one title, where they sit in the hero.
  @ViewBuilder
  private func wordsBlock(_ feature: HomeHeroFeature) -> some View {
    if feature.card.isHeroTitle {
      HeroWordsLayout(isCompact: isCompact, reservesDots: features.count > 1, sideInset: sideInset) {
        mark(feature)
      } meta: {
        metaLine(feature.card)
      } buttons: {
        buttons(feature)
      }
    }
  }

#if os(macOS) || os(iOS) || os(visionOS)
  /// Previous / next at the very sides while the pointer is over a wide hero (Mac, iPad
  /// with a pointer). The Apple TV app's own arrows are private (none in SwiftUI or
  /// AppKit, checked in the 27.2 SDKs), so these are drawn to their measures (Sasha,
  /// 2026-10-30): `chevron.compact`, 6 pt from the edge, no safe area. Over a picture
  /// they stay small and bare, as Apple's do; the rails' plated `PagingArrowButton` is
  /// for arrows over cards (Sasha, 2026-12-01: the banner's were not to change).
  @ViewBuilder
  private var pagingArrows: some View {
    if !isCompact, features.count > 1 {
      HStack(spacing: 0) {
        HeroPagingArrow(symbol: "chevron.compact.left", label: hero.labels.previous,
                        isShown: isHovered) { step(-1) }
        Spacer(minLength: 0)
        HeroPagingArrow(symbol: "chevron.compact.right", label: hero.labels.next,
                        isShown: isHovered) { step(1) }
      }
      .padding(.leading, Metrics.arrowEdgeInset + (pageMargins?.coveredLeading ?? 0))
      .padding(.trailing, Metrics.arrowEdgeInset + (pageMargins?.coveredTrailing ?? 0))
    }
  }
#endif

  // MARK: Words

  /// The title logo in the tvOS hero's budget (28% × 8.5% of the width on a wide page);
  /// the name in its place after a confirmed miss. Its slot keeps its height while the
  /// logo loads, so the words under it do not jump.
  private func mark(_ feature: HomeHeroFeature) -> some View {
    let box = Self.markBox(width: size.width, isCompact: isCompact, logoBasis: logoBasis)
    // Lettered names get more room than a logo: two lines of the hero's type in a logo's
    // width broke short names (Sasha's TODO, 2026-11-04).
    let textMaxWidth = (size.width * (isCompact ? 0.9 : 0.5)).rounded()
    return HeroTitleMark(feature: feature, maxWidth: box.width, maxHeight: box.height,
                         textMaxWidth: textMaxWidth, isCompact: isCompact)
      .id(feature.card.id)
  }

  /// The logo's box in a hero `width` wide; its height is the slot the mark keeps while
  /// the logo loads, and the skeleton keeps the same.
  static func markBox(width: CGFloat, isCompact: Bool, logoBasis: CGFloat? = nil) -> CGSize {
#if os(iOS) || os(visionOS)
    if !isCompact, let logoBasis, logoBasis > 0 { return padLogoBox(shortSide: logoBasis) }
#endif
    guard isCompact else { return wideLogoBox(width: width) }
    return CGSize(width: (width * CompactHeroLogo.widthShare).rounded(),
                  height: (width * CompactHeroLogo.heightShare).rounded())
  }

  /// Scores, then two genres · years · country · seasons — the tvOS banner's line
  /// (`HomeHeroText.metaParts`). One line: when it does not fit, the last parts go first.
  private func metaLine(_ card: MediaCard) -> some View {
    let parts = HomeHeroText.metaParts(for: card, genres: HomeHeroText.Rules.genres)
    return ViewThatFits(in: .horizontal) {
      ForEach((0...parts.count).reversed(), id: \.self) { count in
        HStack(spacing: MediaScoresView.groupSpacing) {
          if card.scores.hasDisplayableScore {
            MediaScoresView(card.scores, showsVotes: HomeHeroText.Rules.showsVotes, bannerLine: true)
          }
          ForEach(parts.prefix(count), id: \.self) { part in
            Text(part)
          }
        }
        .fixedSize()
      }
    }
    .font(TypeScale.heroSecondary)
    .foregroundStyle(.primary.opacity(0.85))
    .lineLimit(2)
  }

  // MARK: Buttons

  /// Play and Bookmarks. tvOS's row adds Details and Next; here, as in the Apple TV
  /// app's phone and Mac heroes, a click on the picture opens the title and the edge
  /// arrows (or a swipe) turn the page (Sasha, 2026-10-31).
  private func buttons(_ feature: HomeHeroFeature) -> some View {
    HStack(spacing: MediaActionMetrics.rowSpacing) {
      playButton(feature)
      if let connect {
        connectButton(connect)
      } else if bookmarkEntries != nil {
        bookmarkMenu(feature)
      }
    }
    .fixedSize()
  }

  /// What the detail page's Play says for this title (`MediaActionCatalog.play`, laid
  /// over this device's positions); plain Play until its details are in. White pill,
  /// dark label — same as the title page and the Apple TV app (Sasha, 2026-11-26).
  private func playButton(_ feature: HomeHeroFeature) -> some View {
    let appearance = Self.playAppearance(feature.play, hero: hero, isCompact: isCompact)
    let isLaunching = pendingPlayID == feature.card.id
    return MediaActionButton(appearance) {
      if !isLaunching { onPlay(feature.card) }
    }
      .environment(\.playLaunching, isLaunching)
      // A keyboard stop on the Mac, as the rails' cards are (Sasha, 2026-12-01): Tab
      // reaches the banner, Return plays, Left / Right still turn it (no rail around it).
      // The pill has no hover look, so the system ring shows the keyboard's focus.
      .railCardInnerControl()
      .keyboardFocusCard("hero-play", look: .ring, shape: Capsule()) {
        if !isLaunching { onPlay(feature.card) }
      }
      .accessibilityIdentifier("piratic.hero.play")
  }

  /// The connect offer as a glass pill beside «Инфо», where Bookmarks sits for a
  /// kino.pub title.
  private func connectButton(_ connect: (label: String, action: () -> Void)) -> some View {
    MediaActionButton(Self.connectAppearance(connect.label)) { connect.action() }
      .railCardInnerControl()
      .keyboardFocusCard("hero-connect", look: .ring, shape: Capsule()) { connect.action() }
      .accessibilityIdentifier("piratic.hero.connect")
  }

  static func connectAppearance(_ label: String) -> MediaActionAppearance {
    MediaActionAppearance(id: .more, chrome: .pill, systemImage: "link",
                          title: label, accessibilityLabel: label)
  }

  /// Play before the hero knows the title's own (`HomeHeroFeature.play`): plain Play, or
  /// the page's (`HomeHero.play`), in the white pill; the phone's short form.
  static func playAppearance(_ play: MediaActionAppearance?, hero: HomeHero,
                             isCompact: Bool) -> MediaActionAppearance {
    var appearance = play ?? hero.play ?? MediaActionAppearance(
      id: .play,
      chrome: .playPill,
      systemImage: "play.fill",
      title: hero.labels.play,
      accessibilityLabel: hero.labels.play
    )
    appearance.chrome = .playPill
    // Phone: «Смотреть» / «Продолжить» / «Пересмотреть», as the title page's (Sasha, 2026-11-10).
    if isCompact { appearance = MediaActionCatalog.compactPlay(appearance) }
    return appearance
  }

  /// The detail page's Bookmarks: a press adds or removes at once (the app's one-press
  /// entry, Safari's button — Sasha, 2026-12-06); the long press is the folders
  /// checkmarked under a heading, the empty line when there are none, then New Folder.
  @ViewBuilder
  private func bookmarkMenu(_ feature: HomeHeroFeature) -> some View {
    let appearance = MediaActionCatalog.bookmark(for: MediaActionContext(
      playback: .play(season: nil, episode: nil),
      isSeries: feature.card.isSeries,
      isBookmarked: feature.isBookmarked
    ))
    if let quick = MediaCardContextEntry.quickBookmark(in: bookmarkEntries?(feature.card) ?? []) {
      // The detail page's own circle (`MediaBookmarkControl`), so the two match in
      // shape, size and glyph weight (Sasha, 2026-12-09).
      MediaBookmarkControl(appearance, action: quick.handler) {
        bookmarkMenuItems(feature)
      }
      .accessibilityLabel(Text(hero.labels.bookmark))
      .accessibilityIdentifier("piratic.hero.bookmark")
    } else {
      Menu {
        bookmarkMenuItems(feature)
      } label: {
        MediaActionLabel(appearance)
      }
#if !os(macOS)
      .menuActionDismissBehavior(.disabled)
#endif
      .mediaActionStyle(appearance)
      .accessibilityLabel(Text(hero.labels.bookmark))
      .accessibilityIdentifier("piratic.hero.bookmark")
    }
  }

  @ViewBuilder
  private func bookmarkMenuItems(_ feature: HomeHeroFeature) -> some View {
    let menu = bookmarkFolders(for: feature.card)
    Section {
      if menu.folders.isEmpty {
        Text(hero.labels.noBookmarkFolders)
      } else {
        ForEach(menu.folders) { folder in
          Toggle(isOn: Binding(get: { folder.isOn }, set: { _ in folder.handler() })) {
            Text(folder.title)
          }
        }
      }
    } header: {
      Text(hero.labels.bookmark)
    }
    .onAppear { isMenuOpen = true }
    .onDisappear { isMenuOpen = false }
    ForEach(menu.footer) { item in
      Button(action: item.handler) {
        Label(item.title, systemImage: item.systemImage)
      }
    }
  }

  private func bookmarkFolders(for card: MediaCard)
    -> (folders: [MediaCardContextAction], footer: [MediaCardContextAction]) {
    for entry in bookmarkEntries?(card) ?? [] {
      if case .submenu(_, _, _, let children, let footer) = entry {
        return (children, footer)
      }
    }
    return ([], [])
  }



  // MARK: Metrics

  enum Metrics {
    static let wordSpacing: CGFloat = 8
    /// Under the logo, a little more than between the lines: tvOS's 24 against 14.
    static let markGap: CGFloat = 6
    static let buttonsGap: CGFloat = 12
    /// The phone hero's height under the bars, in 16:10 stills: the still, and under it
    /// the part of the words that does not sit on the picture.
    static let compactStillsTall: CGFloat = 1.6
    static let arrowEdgeInset: CGFloat = 6
    static let bottomInset: CGFloat = 28
    /// The dots' own band under the buttons.
    static let dotsBottom: CGFloat = 12
    static let dotsReserve: CGFloat = 48
    /// The iPad banner's most of the screen's height: the Apple TV app's, sidebar hidden.
    static let wideScreenShare: CGFloat = 0.775
  }

}

// MARK: - Words layout

/// Where the hero's words stand: the logo's slot, the meta line, the buttons, on the
/// page's margins and over the dots' band. The carousel and its skeleton both lay out
/// through this one view, so the skeleton cannot drift from the banner it stands for
/// (Sasha, 2026-12-04).
struct HeroWordsLayout<Mark: View, Meta: View, Buttons: View>: View {
  let isCompact: Bool
  /// More than one title: the dots run under the buttons, and the words keep clear of them.
  let reservesDots: Bool
  let sideInset: CGFloat
  @ViewBuilder let mark: Mark
  @ViewBuilder let meta: Meta
  @ViewBuilder let buttons: Buttons
  @Environment(\.pageMargins) private var pageMargins

  var body: some View {
    let alignment: HorizontalAlignment = isCompact ? .center : .leading
    VStack(alignment: alignment, spacing: HomeHeroCarousel.Metrics.wordSpacing) {
      VStack(alignment: alignment, spacing: HomeHeroCarousel.Metrics.wordSpacing) {
        mark
          .padding(.bottom, HomeHeroCarousel.Metrics.markGap)
        // No synopsis for now: kino.pub's plot is long and its first sentences are
        // rarely a tagline. Back once there is a quick source of a short one (Sasha,
        // 2026-10-30); two genres say more in the meantime.
        meta
      }
      .multilineTextAlignment(isCompact ? .center : .leading)
      .shadow(color: .black.opacity(0.32), radius: 7, y: 2)
      .accessibilityElement(children: .combine)
      // The words float over the pager: a swipe or tap on them goes to the page under
      // them (turn, open the title). Only the buttons take touches of their own.
      .allowsHitTesting(false)

      buttons
        .fixedSize()
        .padding(.top, HomeHeroCarousel.Metrics.buttonsGap)
    }
    .frame(maxWidth: .infinity, alignment: isCompact ? .center : .leading)
    // Clear of the iPad's sidebar and the iPhone's notch where the page measured
    // them (`PageMargins`); the picture still runs under both.
    .padding(.leading, pageMargins?.leading ?? sideInset)
    .padding(.trailing, pageMargins?.trailing ?? sideInset)
    .padding(.bottom, reservesDots ? HomeHeroCarousel.Metrics.dotsReserve : HomeHeroCarousel.Metrics.bottomInset)
  }
}

// MARK: - Skeleton

/// The hero's place while its titles are on their way (first launch, just signed in,
/// a guest page waiting on TMDB): the banner as it will stand, without the picture.
/// Always dark, as the banner is over its picture and its scrim; the words laid out by
/// the banner's own `HeroWordsLayout`, the logo's slot and the meta line redacted to the
/// system's placeholders; the buttons the banner's own — the white pill and its
/// neighbour — with their words, which are known before any title is; the dots' band
/// kept. Nothing moves when the carousel takes over (Sasha, 2026-11-30, 2026-12-04).
struct HomeHeroSkeleton: View {
  let hero: HomeHero
  let size: CGSize
  let topBleed: CGFloat
  let sideInset: CGFloat
  let isCompact: Bool
  /// The window's shorter side (`HomeHeroCarousel.markBox`).
  var logoBasis: CGFloat? = nil
  /// In Bookmarks' place while no source is connected: «Подключить источник».
  let connect: (label: String, action: () -> Void)?
  /// Signed in: the banner's second button is Bookmarks.
  let showsBookmarks: Bool

  var body: some View {
    HeroWordsLayout(isCompact: isCompact, reservesDots: true, sideInset: sideInset) {
      let box = HomeHeroCarousel.markBox(width: size.width, isCompact: isCompact, logoBasis: logoBasis)
      // The logo's slot, its height held as the banner's is while a logo loads.
      Text(verbatim: "Placeholder title")
        .font(TypeScale.heroTitle)
        .redacted(reason: .placeholder)
        .frame(minHeight: box.height, alignment: isCompact ? .bottom : .bottomLeading)
    } meta: {
      Text(verbatim: "Placeholder · genre · 2026")
        .font(TypeScale.heroSecondary)
        .foregroundStyle(.primary.opacity(0.85))
        .redacted(reason: .placeholder)
    } buttons: {
      HStack(spacing: MediaActionMetrics.rowSpacing) {
        MediaActionButton(HomeHeroCarousel.playAppearance(nil, hero: hero, isCompact: isCompact)) {}
        if let connect {
          MediaActionButton(HomeHeroCarousel.connectAppearance(connect.label)) {}
        } else if showsBookmarks {
          let bookmark = MediaActionCatalog.bookmark(for: MediaActionContext(
            playback: .play(season: nil, episode: nil), isSeries: false, isBookmarked: false))
          MediaActionButton(bookmark) {}
        }
      }
      // Drawn as they will be, but nothing to press until a title is in.
      .allowsHitTesting(false)
    }
    .frame(width: size.width, height: size.height, alignment: isCompact ? .bottom : .bottomLeading)
    .background(alignment: .bottom) {
      ZStack {
        Color.black
        Rectangle().fill(.fill.quaternary)
        HeroScrim(isCompact: isCompact)
      }
      .frame(width: size.width, height: size.height + topBleed)
      .allowsHitTesting(false)
    }
    .environment(\.colorScheme, .dark)
    .accessibilityHidden(true)
  }
}

// MARK: - Backdrop

/// Which page the scroll is on, and whether it is at rest there. Written only when one
/// of them changes — a few times a turn, never per frame — and read by the dots, the
/// taps and the clock.
@Observable
final class HeroPager {
  struct Reading: Equatable {
    /// The page nearest the scroll position.
    var page = 0
    /// Exactly on that page, not part-way through a turn.
    var isAtRest = true
    /// The scroll has reported at least once; until then `page` is only the default.
    var isMeasured = false
    /// The leading content inset. On the Mac it grows while the sidebar comes in at
    /// launch (0 → 144 → 220 pt) and the scroll view keeps its offset, so the page slides
    /// off by the difference with no width change and no scroll phase to notice it.
    var inset: CGFloat = 0

    init() {}

    init(_ geometry: ScrollGeometry) {
      let width = geometry.containerSize.width
      // Counted from the inset edge: on a Mac the page runs under the floating sidebar,
      // which sets a leading content inset as wide as the sidebar. A page at rest then
      // sits at offset `n × width − inset`, and the bare offset read as a page part-way
      // through a turn — two pictures at once, until a resize moved the inset (Sasha,
      // 2026-10-31).
      let position = width > 0 ? (geometry.contentOffset.x + geometry.contentInsets.leading) / width : 0
      page = Int(position.rounded())
      isAtRest = abs(position - position.rounded()) <= 0.001
      isMeasured = width > 0
      inset = geometry.contentInsets.leading
    }
  }

  var reading = Reading()
  var page: Int { reading.page }

  /// The two pages a hand on the pager is between (the same page twice at rest on one).
  /// Set only while a finger or trackpad drives the pager, and only when it changes.
  struct HandSpan: Equatable {
    var lower: Int
    var upper: Int
  }

  var hand: HandSpan?
  /// The continuous scroll position in pages, every frame the scroll moves. Read only by
  /// the small modifiers that fade and scale under a hand (`HeroHandMotion`,
  /// `HeroWordsHandFade`), and by them only while a hand drives the pager, so a frame of
  /// scrolling re-evaluates those modifiers and nothing else.
  var position: CGFloat = 0

  static func position(_ geometry: ScrollGeometry) -> CGFloat {
    let width = geometry.containerSize.width
    guard width > 0 else { return 0 }
    return (geometry.contentOffset.x + geometry.contentInsets.leading) / width
  }

  static func span(at position: CGFloat, pages: Int) -> HandSpan? {
    guard pages > 0 else { return nil }
    let last = pages - 1
    let lower = min(max(Int((position + 0.001).rounded(.down)), 0), last)
    let upper = min(max(Int((position - 0.001).rounded(.up)), lower), last)
    return HandSpan(lower: lower, upper: upper)
  }
}

/// A picture's fade and drift while a hand turns the hero: a pure function of where the
/// pager is between its two pages, so the turn follows the finger and goes back with it.
/// Off a hand, the timed values the dissolve animates.
private struct HeroHandMotion: ViewModifier {
  struct Role: Equatable {
    var lower: Int
    var isUpper: Bool
    var isSingle: Bool
    var isReady: Bool
    var isOtherReady: Bool
  }

  let pager: HeroPager
  let role: Role?
  let timedScale: CGFloat
  let timedAnchor: UnitPoint
  let timedOpacity: Double
  let animation: Animation?

  func body(content: Content) -> some View {
    let values = role.map(handValues) ?? (timedScale, timedAnchor, timedOpacity)
    content
      .animation(role == nil ? animation : nil) {
        $0.scaleEffect(values.0, anchor: values.1)
      }
      .opacity(values.2)
  }

  private func handValues(_ role: Role) -> (CGFloat, UnitPoint, Double) {
    if role.isSingle { return (1, .center, 1) }
    let progress = min(max(pager.position - CGFloat(role.lower), 0), 1)
    if role.isUpper {
      // The next page's picture: in as the pager comes to it, settling from larger.
      let opacity: Double = role.isReady ? (role.isOtherReady ? Double(progress) : 1) : 0
      return (1 + HeroArtworkTransition.drift * (1 - progress), .leading, opacity)
    }
    // The page the pager leaves forward: under the other one, growing a little.
    return (1 + HeroArtworkTransition.outgoingDrift * progress, .trailing, role.isReady ? 1 : 0)
  }
}

/// The words of the page the hand started on, fading as the pager leaves it: gone a
/// quarter of the way, back as it returns.
private struct HeroWordsHandFade: ViewModifier {
  let pager: HeroPager
  /// The page whose words show; nil when no hand drives the pager.
  let page: Int?

  func body(content: Content) -> some View {
    content.opacity(opacity)
  }

  private var opacity: Double {
    guard let page else { return 1 }
    let distance = abs(pager.position - CGFloat(page))
    return Double(max(0, 1 - distance / HomeHeroCarousel.handWordsGone))
  }
}

#if os(macOS)
/// How far the page is pulled down past its top (the rubber band), every frame of it.
/// Written by the page's scroll view, read only by `HeroStretchEffect`.
@Observable
public final class HeroStretch {
  public var overscroll: CGFloat = 0
  public init() {}
}

private struct HeroStretchKey: EnvironmentKey {
  static var defaultValue: HeroStretch? { nil }
}

public extension EnvironmentValues {
  var heroStretch: HeroStretch? {
    get { self[HeroStretchKey.self] }
    set { self[HeroStretchKey.self] = newValue }
  }
}

/// The picture zooms from its foot to fill the rubber band above it, as the Apple TV
/// app's does, instead of the hero coming down off a white gap (Sasha, 2026-12-05).
private struct HeroStretchEffect: ViewModifier {
  let stretch: HeroStretch?
  let height: CGFloat

  func body(content: Content) -> some View {
    let overscroll = max(stretch?.overscroll ?? 0, 0)
    // Kept to the hero's own width: zoomed, the picture's sides spilled under the
    // sidebar's glass and showed through it as a coloured band (Sasha's recording,
    // 2026-12-05). The mask runs up over the band and no further sideways.
    content
      .scaleEffect(height > 0 && overscroll > 0 ? 1 + overscroll / height : 1, anchor: .bottom)
      .mask(alignment: .bottom) {
        Rectangle().frame(height: height + overscroll)
      }
  }
}
#endif

/// The system's paging, held to the next or previous page under a hand: a fast flick
/// sailed through several titles (Sasha, 2026-12-05), where the Apple TV app's hero
/// stops on the next one. Code turns (`isLimited` false) go wherever they are sent —
/// the jump back onto the middle lap crosses a whole lap.
private struct HeroOnePagePaging: ScrollTargetBehavior {
  let isLimited: Bool

  func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
    PagingScrollTargetBehavior.paging.updateTarget(&target, context: context)
    let width = context.containerSize.width
    guard isLimited, width > 0 else { return }
    let start = context.originalTarget.rect.minX
    // Pages from the gesture's start to where paging would land, whole pages: the
    // paged target is on a page edge even when the gesture began part-way.
    let pages = ((target.rect.minX - start) / width).rounded()
    let base = target.rect.minX - pages * width
    target.rect.origin.x = base + min(max(pages, -1), 1) * width
  }
}

/// The incoming frame stays transparent until its bitmap is ready. Only the old
/// frame and one incoming frame are mounted, even when the gesture changes direction.
private struct HeroArtworkTransition: View {
  let features: [HomeHeroFeature]
  let slots: [HomeHeroCarousel.Slot]
  let pager: HeroPager
  let settledIndex: Int
  let isPaging: Bool
  @Binding var presentedID: Int?
  let width: CGFloat
  let height: CGFloat
  let topBleed: CGFloat
  let isCompact: Bool
  /// The trailer playing over the settled title's picture.
  let video: HeroVideoPlayback?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var shown: HomeHeroFeature?
  @State private var fading: HomeHeroFeature?
  @State private var revealsIncoming = false
  /// Pictures that have painted: a hand's turn fades in only a picture that is there.
  @State private var readyIDs: Set<Int> = []

  /// The two pages a hand has the pager between, as titles: the lower page's below.
  private var handPair: (lower: HomeHeroFeature, upper: HomeHeroFeature, span: HeroPager.HandSpan)? {
    guard let span = pager.hand, slots.indices.contains(span.lower), slots.indices.contains(span.upper)
    else { return nil }
    return (features[slots[span.lower].index], features[slots[span.upper].index], span)
  }

  private var target: HomeHeroFeature {
    if isPaging, pager.reading.isMeasured, slots.indices.contains(pager.page) {
      return features[slots[pager.page].index]
    }
    return features[settledIndex]
  }

  var body: some View {
    let current = shown ?? target
    let desired = fading ?? target
    let hand = handPair
    let incoming: HomeHeroFeature? = hand != nil ? nil : (desired.card.id == current.card.id ? nil : desired)
    // Under a hand, the two pages it is between; otherwise the settled picture and the
    // one dissolving in. One `ForEach` keyed by title for both, so a picture keeps its
    // view (and its decoded bitmap) when the hand lets go or takes hold.
    let layers: [HomeHeroFeature] = if let hand {
      hand.lower.card.id == hand.upper.card.id ? [hand.lower] : [hand.lower, hand.upper]
    } else {
      [current] + (incoming.map { [$0] } ?? [])
    }
    ZStack {
      ForEach(layers, id: \.card.id) { feature in
        let isIncoming = feature.card.id != current.card.id
        let waits = isIncoming && !revealsIncoming
        HeroPagePicture(feature: feature, width: width, height: height, topBleed: topBleed,
                        isCompact: isCompact,
                        underVideo: hand == nil && !isIncoming && incoming == nil && video?.cardID == feature.card.id,
                        onReady: { pictureReady(feature) })
          // The turn reads as movement, with no edge in the frame: both pictures drift
          // the way the page turns by scaling from one side, never below 1×, so each
          // always covers the hero. The incoming one settles from a little larger, the
          // outgoing one grows a little as it goes under it. An offset left the old
          // picture's hard edge showing beside the new one (Sasha, 2026-12-01).
          // Longer than the dissolve and easing out, so the travel is still seen once
          // the new picture is fully in (at the dissolve's own pace it was over before
          // it could be seen — about 1 % on the Mac, 2026-12-01).
          // Under a hand the same fade and drift follow the scroll position instead
          // (Sasha, 2026-12-05: swipes never followed the finger).
          .modifier(HeroHandMotion(
            pager: pager,
            role: hand.map { handRole(for: feature, in: $0) },
            timedScale: driftScale(for: feature, isIncoming: isIncoming, incoming: incoming, current: current),
            timedAnchor: driftAnchor(for: feature, isIncoming: isIncoming, incoming: incoming, current: current),
            timedOpacity: waits ? 0 : 1,
            animation: reduceMotion ? nil : driftMotion))
          .transition(.identity)
      }
      // Over the settled picture only, fading in once it is ready and out at its end or
      // when the hero turns; the scrim stays above it for the words.
      ZStack(alignment: .top) {
        if let video, incoming == nil, video.cardID == current.card.id {
          HeroVideoLayer(player: video.player, width: width, height: height,
                         topBleed: topBleed, isCompact: isCompact)
            .transition(.opacity)
        }
      }
      .frame(width: width, height: height, alignment: .top)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: video?.cardID)
      HeroScrim(isCompact: isCompact)
    }
    .clipped()
    .onAppear {
      shown = current
      presentedID = current.card.id
    }
    .onChange(of: target) { _, feature in
      if shown?.card.id == feature.card.id { shown = feature }
    }
    .onChange(of: pager.hand) { _, span in
      if span == nil {
        // The hand let go off a page it could not show yet: the settled title
        // dissolves in once its picture is there, as after a code turn.
        if readyIDs.contains(target.card.id) { present(target) }
      } else {
        commitIfResting()
      }
    }
  }

  private func handRole(for feature: HomeHeroFeature,
                        in hand: (lower: HomeHeroFeature, upper: HomeHeroFeature, span: HeroPager.HandSpan))
    -> HeroHandMotion.Role {
    let isUpper = feature.card.id == hand.upper.card.id && hand.lower.card.id != hand.upper.card.id
    let other = isUpper ? hand.lower : hand.upper
    return HeroHandMotion.Role(lower: hand.span.lower,
                               isUpper: isUpper,
                               isSingle: hand.lower.card.id == hand.upper.card.id,
                               isReady: readyIDs.contains(feature.card.id),
                               isOtherReady: readyIDs.contains(other.card.id))
  }

  private func pictureReady(_ feature: HomeHeroFeature) {
    if !readyIDs.contains(feature.card.id) { readyIDs.insert(feature.card.id) }
    if pager.hand != nil {
      commitIfResting()
    } else {
      present(feature)
    }
  }

  /// A hand has the pager at rest on one page whose picture is in: that picture is the
  /// shown one now. It already stands there at full, so nothing changes on screen.
  private func commitIfResting() {
    guard let hand = handPair, hand.span.lower == hand.span.upper,
          readyIDs.contains(hand.lower.card.id) else { return }
    let feature = hand.lower
    guard shown?.card.id != feature.card.id || fading != nil else { return }
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      shown = feature
      fading = nil
      revealsIncoming = false
    }
    presentedID = feature.card.id
  }

  /// How much larger the incoming picture starts…
  static let drift: CGFloat = 0.1
  /// …and how much the outgoing one grows as it goes.
  static let outgoingDrift: CGFloat = 0.06

  /// At once, whatever turned the page: the arrows' turns used to wait for the words to
  /// fade first, and read as a pause before anything moved (Sasha, 2026-12-05). The
  /// words fade out over the dissolve's first part instead.
  private var driftMotion: Animation {
    Animation.easeOut(duration: 1.1)
  }

  private func driftScale(for feature: HomeHeroFeature, isIncoming: Bool,
                          incoming: HomeHeroFeature?, current: HomeHeroFeature) -> CGFloat {
    guard !reduceMotion, incoming != nil else { return 1 }
    if isIncoming { return revealsIncoming ? 1 : 1 + Self.drift }
    return revealsIncoming ? 1 + Self.outgoingDrift : 1
  }

  /// Forward, both pictures move toward the leading side: the incoming one shrinks to
  /// its leading edge, the outgoing one grows from its trailing edge. Back, mirrored.
  private func driftAnchor(for feature: HomeHeroFeature, isIncoming: Bool,
                           incoming: HomeHeroFeature?, current: HomeHeroFeature) -> UnitPoint {
    guard let incoming else { return .center }
    let forward = turnDirection(to: incoming, from: current) > 0
    return isIncoming == forward ? .leading : .trailing
  }

  /// +1 when `feature` is the next title (it comes in from the trailing side), −1 when
  /// the previous one — the short way round the loop.
  private func turnDirection(to feature: HomeHeroFeature, from current: HomeHeroFeature) -> CGFloat {
    let count = features.count
    guard count > 1,
          let to = features.firstIndex(where: { $0.card.id == feature.card.id }),
          let from = features.firstIndex(where: { $0.card.id == current.card.id }) else { return 1 }
    let ahead = (to - from + count) % count
    return ahead <= count / 2 ? 1 : -1
  }

  private func present(_ feature: HomeHeroFeature) {
    guard pager.hand == nil, let shown, feature.card.id != shown.card.id,
          feature.card.id == target.card.id, fading == nil else { return }
    fading = feature
    presentedID = feature.card.id
    // A cross-dissolve as long as the Apple TV app's (about half a second), starting
    // with the old words' fade, not after it.
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.5)) {
      revealsIncoming = true
    } completion: {
      // A hand that took hold meanwhile has shown its own page.
      guard fading?.card.id == feature.card.id else { return }
      self.shown = feature
      fading = nil
      revealsIncoming = false
    }
  }
}

/// The trailer in the picture's own box. Phone: over the sharp still under the bars
/// only, fading into the blurred still below as the title page's does — nothing blurs
/// live video. Wide: the whole picture.
private struct HeroVideoLayer: View {
  let player: AVPlayer
  let width: CGFloat
  let height: CGFloat
  let topBleed: CGFloat
  let isCompact: Bool

  var body: some View {
#if os(iOS) || os(visionOS)
    if isCompact {
      let still = min((width * CompactHeroStill.tallness).rounded(), max(height - topBleed, 0))
      TrailerVideoLayer(player: player)
        .frame(width: width,
               height: CompactHeroPicture.fromTopPictureHeight(width: width, topBleed: topBleed,
                                                               stillHeight: still))
        .mask { CompactHeroPicture.fromTopFade }
        .allowsHitTesting(false)
    } else {
      TrailerVideoLayer(player: player)
        .frame(width: width, height: height)
        .allowsHitTesting(false)
    }
#else
    TrailerVideoLayer(player: player)
      .frame(width: width, height: height)
      .allowsHitTesting(false)
#endif
  }
}

/// One stationary picture.
private struct HeroPagePicture: View {
  let feature: HomeHeroFeature
  let width: CGFloat
  let height: CGFloat
  let topBleed: CGFloat
  let isCompact: Bool
  /// A trailer plays over it: the phone's sharp still steps aside, as on the title page —
  /// both fading out over the same run were a double exposure (Sasha, 2026-11-30).
  var underVideo = false
  let onReady: () -> Void
  /// Leading cover from `PageMargins` (iPad sidebar). Shifts the fill so the subject
  /// sits in the content column, not under the glass.
  @Environment(\.pageMargins) private var pageMargins

  static func decodeSize(width: CGFloat, height: CGFloat, topBleed: CGFloat,
                         isCompact: Bool) -> CGSize {
#if os(iOS) || os(visionOS)
    if isCompact {
      let still = min((width * CompactHeroStill.tallness).rounded(), max(height - topBleed, 0))
      return CGSize(width: width, height: topBleed + still)
    }
    return WideHeroPicture.decodeSize(width: width)
#else
    return CGSize(width: width, height: height)
#endif
  }

  var body: some View {
    ZStack(alignment: .top) {
      Color.black
      picture
    }
    .frame(width: width, height: height)
  }

  /// The picture from the top of the screen. Cropped, it keeps its top — heads and
  /// skies, not the middle. On a phone the 16:10 still starts under the bars, as the
  /// title page has it (Sasha, 2026-11-16): sharp from the top of the screen, fading
  /// into glass below. With an iPad sidebar open, the fill is shifted so the subject
  /// stays framed in the content column.
  @ViewBuilder
  private var picture: some View {
#if os(iOS) || os(visionOS)
    if isCompact {
      CompactHeroPicture(urls: feature.backdropCandidates, width: width,
                         height: height, topBleed: topBleed,
                         stillHeight: min((width * CompactHeroStill.tallness).rounded(),
                                          max(height - topBleed, 0)),
                         fromTop: true, showsSharp: !underVideo,
                         onLoaded: onReady, onFailed: onReady)
    } else {
      WideHeroPicture(urls: feature.backdropCandidates, width: width, height: height,
                      coveredLeading: pageMargins?.coveredLeading ?? 0,
                      onLoaded: onReady, onFailed: onReady)
    }
#else
    FallbackRemoteImage(urls: feature.backdropCandidates, contentMode: .fill,
                        size: CGSize(width: width, height: height),
                        resizeMode: .fillTop, paintsFromMemory: true,
                        onLoaded: onReady, onFailed: onReady)
      .frame(width: width, height: height, alignment: .top)
      .clipped()
#endif
  }
}

/// Wide: the tvOS hero's own legibility texture (`HeroBannerOverlay`) — the leading
/// edge and the foot shaded under the words. Phone: the words are centred, so the shade
/// is the foot alone, the way the Apple TV app's phone hero has it.
private struct HeroScrim: View {
  let isCompact: Bool

  var body: some View {
    if isCompact {
      CompactHeroScrim()
    } else {
      HeroLegibilityTexture(tone: .black)
    }
  }
}

#if os(macOS) || os(iOS) || os(visionOS)
/// One hover arrow: the glyph shows while the pointer is anywhere on the hero, in the
/// secondary colour; over the arrow's own 28 × 52 pt box a dark material capsule comes
/// up 2 pt around the glyph; pressed, the glyph turns primary. The box is what takes the
/// click and the hover.
private struct HeroPagingArrow: View {
  let symbol: String
  let label: String
  let isShown: Bool
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 26))
    }
    .buttonStyle(HeroPagingArrowStyle(isHovered: isHovered))
    .frame(width: 32, height: 52)
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .opacity(isShown || isHovered ? 1 : 0)
    .animation(.easeInOut(duration: 0.2), value: isShown || isHovered)
    // No tooltip: screen readers get the label, the arrow says the rest.
    .accessibilityLabel(Text(label))
  }
}

private struct HeroPagingArrowStyle: ButtonStyle {
  let isHovered: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(configuration.isPressed ? .primary : .secondary)
      .padding(3)
      .background {
        if isHovered {
          Capsule()
            .fill(.thinMaterial)
            .overlay(Capsule().fill(Color(white: 0.1).opacity(0.5)))
        }
      }
      .frame(width: 32, height: 52)
      .contentShape(Rectangle())
      .animation(.easeOut(duration: 0.15), value: isHovered)
  }
}
#endif

// MARK: - Paging dots

/// The title logo, or the name after a confirmed miss, and the other name under it — the
/// title page hero's line, by the same rule (`TitleLogoCaption`), under a logo no wider
/// than the logo is drawn (Sasha, 2026-11-04). The banner knows no partner title from
/// enrichment: it makes no details request, so only kino.pub's own two names count.
private struct HeroTitleMark: View {
  let feature: HomeHeroFeature
  let maxWidth: CGFloat
  let maxHeight: CGFloat
  let textMaxWidth: CGFloat
  let isCompact: Bool

  @State private var reportedMark: TitleLogoMark = .empty
  @State private var deliveredLanguage: WorkerArtworkLanguageTag?

  private var card: MediaCard { feature.card }
  private var mark: TitleLogoMark {
    TitleLogoCaption.resolvedMark(reportedMark, logoURL: feature.logoURL)
  }
  private var caption: String? {
    TitleLogoCaption.line(mark: mark, deliveredLanguage: deliveredLanguage,
                          logoURL: feature.logoURL, localized: card.title,
                          original: card.subtitle ?? card.title)
  }

  var body: some View {
    let alignment: HorizontalAlignment = isCompact ? .center : .leading
    SecondLineCappedToFirst(capsWidth: mark == .logo, alignment: alignment) {
      TitleLogoSlot(resolution: feature.logo, maxWidth: maxWidth, maxHeight: maxHeight,
                    textMaxWidth: textMaxWidth, alignment: alignment,
                    onMarkChange: { reportedMark = $0 },
                    onDeliveredLanguageChange: { if let language = $0 { deliveredLanguage = language } }) {
        Text(card.title)
          .font(TypeScale.heroTitle)
          .foregroundStyle(.white)
          .lineLimit(2)
          .multilineTextAlignment(isCompact ? .center : .leading)
      }
      .frame(minHeight: maxHeight, alignment: isCompact ? .bottom : .bottomLeading)
      if let caption {
        Text(caption)
          .font(TypeScale.heroSecondary)
          .foregroundStyle(.white.opacity(0.7))
          .lineLimit(2)
          .multilineTextAlignment(isCompact ? .center : .leading)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, mark == .logo ? 12 : 6)
      }
    }
  }
}

/// The paging dots with the running title's progress in them, the way the Apple TV app
/// draws them. They are also the clock: `onAdvance` when the title's time is up; a dot
/// clicked or tapped is `onSelect`.
///
/// iOS: the system control — `UIPageControl` with `UIPageControlTimerProgress`, what
/// the tvOS hero uses. macOS has no page control at all (no AppKit class, and SwiftUI's
/// page style is unavailable there, checked in the 27.2 SDK): the same control drawn —
/// the dots' size and spacing, the current one a capsule the title's time fills, each
/// dot a button.
struct HomeHeroPageDots: View {
  let count: Int
  /// The title the hero rests on: its dwell runs, and a new one starts it over.
  let current: Int
  /// Read here only, so a drag redraws the dots and nothing else around them.
  let pager: HeroPager
  let slots: [HomeHeroCarousel.Slot]
  let advances: Bool
  let dwellReset: Int
  let dwell: TimeInterval
  /// The current title's trailer while it plays; its time fills the capsule meanwhile.
  let video: AVPlayer?
  let onAdvance: () -> Void
  let onSelect: (Int) -> Void

  /// The dot follows the gesture as soon as it crosses into the next page.
  private var shown: Int {
    guard !slots.isEmpty else { return current }
    let page = min(max(pager.page, 0), slots.count - 1)
    return slots[page].index
  }

  var body: some View {
#if os(iOS) || os(visionOS)
    SystemPageDots(count: count, current: current, shown: shown, advances: advances,
                   dwellReset: dwellReset, dwell: dwell, video: video, onAdvance: onAdvance, onSelect: onSelect)
      .fixedSize()
#else
    DrawnPageDots(count: count, current: current, shown: shown, advances: advances,
                  dwellReset: dwellReset, dwell: dwell, onAdvance: onAdvance, onSelect: onSelect)
#endif
  }
}

#if os(iOS) || os(visionOS)
private struct SystemPageDots: UIViewRepresentable {
  let count: Int
  let current: Int
  let shown: Int
  let advances: Bool
  let dwellReset: Int
  let dwell: TimeInterval
  let video: AVPlayer?
  let onAdvance: () -> Void
  let onSelect: (Int) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  static func dismantleUIView(_ control: UIPageControl, coordinator: Coordinator) {
    coordinator.follow(nil, timer: nil)
  }

  func makeUIView(context: Context) -> UIPageControl {
    let control = UIPageControl()
    control.hidesForSinglePage = true
    control.backgroundStyle = .minimal
    control.overrideUserInterfaceStyle = .dark
    control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)),
                      for: .valueChanged)
    let timer = UIPageControlTimerProgress(preferredDuration: dwell)
    // Past the last page the timer asks for the first one instead of stopping there.
    timer.resetsToInitialPageAfterEnd = true
    timer.delegate = context.coordinator
    control.progress = timer
    return control
  }

  func updateUIView(_ control: UIPageControl, context: Context) {
    context.coordinator.onAdvance = onAdvance
    context.coordinator.onSelect = onSelect
    guard let timer = control.progress as? UIPageControlTimerProgress else { return }
    if control.numberOfPages != count { control.numberOfPages = count }
    if control.currentPage != shown { control.currentPage = shown }
    if context.coordinator.current != current || context.coordinator.dwellReset != dwellReset {
      context.coordinator.current = current
      context.coordinator.dwellReset = dwellReset
      // A new title gets its whole dwell, whoever turned the page.
      timer.currentProgress = 0
      context.coordinator.follow(nil, timer: timer)
    }
    // While the trailer plays the banner holds (`advances` is false) and the capsule
    // follows the trailer's time from where the dwell stood, so it reaches its end with
    // the trailer and the title turns then (Sasha, 2026-12-10: it stood still before).
    context.coordinator.follow(video, timer: timer)
    // By the timer's own state, not by a change of `advances`: a timer whose delegate
    // refused its page (`shouldAdvanceToPage` → false, the carousel turns instead) stops
    // at the end of that dwell, while `advances` stays true the whole time. Gated on a
    // change, nothing ever resumed it and the hero stood on its second title until a
    // finger flipped `advances` (Sasha, 2026-12-01).
    if advances, !timer.isRunning {
      timer.resumeTimer()
    } else if !advances, timer.isRunning {
      timer.pauseTimer()
    }
  }

  @MainActor
  final class Coordinator: NSObject, @preconcurrency UIPageControlTimerProgressDelegate {
    var onAdvance: () -> Void = {}
    var onSelect: (Int) -> Void = { _ in }
    var current = -1
    var dwellReset = 0
    private weak var followed: AVPlayer?
    private weak var followedTimer: UIPageControlTimerProgress?
    private var timeObserver: Any?
    /// Where the dwell stood when the trailer began: the trailer fills the rest.
    private var startProgress: Float = 0
    /// The trailer's time when the capsule began following it: a preview that starts past
    /// an intro fills from there, not with a jump.
    private var startSeconds: Double?

    /// Fills the capsule with `player`'s time, or stops doing so (nil). The timer's own
    /// fill stays where the trailer left it, so it resumes from there once it ends.
    func follow(_ player: AVPlayer?, timer: UIPageControlTimerProgress?) {
      guard player !== followed || (player == nil && timeObserver != nil) else { return }
      if let timeObserver { followed?.removeTimeObserver(timeObserver) }
      timeObserver = nil
      followed = player
      followedTimer = timer
      guard let player, let timer else { return }
      startProgress = min(max(timer.currentProgress, 0), 1)
      startSeconds = nil
      // Coarse on purpose: the capsule is a few points wide, and a 30 Hz observer would
      // wake the main thread for nothing.
      let interval = CMTime(value: 1, timescale: 4)
      timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) {
        [weak self, weak player] time in
        MainActor.assumeIsolated {
          guard let self, let timer = self.followedTimer, let item = player?.currentItem else { return }
          let duration = item.duration.seconds
          guard duration.isFinite, duration > 0 else { return }
          let from = self.startSeconds ?? time.seconds
          if self.startSeconds == nil { self.startSeconds = from }
          guard duration > from else { return }
          let fraction = Float(min(max((time.seconds - from) / (duration - from), 0), 1))
          // Just short of the end: the timer's own last instant turns the title once the
          // trailer has ended and the hold lets go, not the trailer's final frames.
          let value = min(self.startProgress + (1 - self.startProgress) * fraction, 0.98)
          // Never backwards: a seek on reclaim or a late duration must not shrink it.
          if value > timer.currentProgress { timer.currentProgress = value }
        }
      }
    }

    /// The control would turn its own page; the carousel turns it instead, and the dots
    /// follow the carousel.
    func pageControlTimerProgress(_ progress: UIPageControlTimerProgress,
                                  shouldAdvanceToPage page: Int) -> Bool {
      onAdvance()
      return false
    }

    /// A tap or scrub on the dots: the carousel goes there, and sets the dots back.
    @objc func changed(_ control: UIPageControl) {
      onSelect(control.currentPage)
    }
  }
}
#else
/// The Mac's page dots, drawn: macOS has no page control (`.page` styles are unavailable,
/// no NSPageControl in the 27.2 SDK). Built as UIPageControl and Plozz's dots behave:
/// one capsule per dot that stretches into the running one in a single animation (no
/// swap of shapes, which jumped), a row of fixed width, the running one filling as it
/// dwells, a tap or a scrub along the row picks a page, and a plate behind the row while
/// the pointer is over it (Sasha, 2026-11-04).
private struct DrawnPageDots: View {
  let count: Int
  let current: Int
  let shown: Int
  let advances: Bool
  let dwellReset: Int
  let dwell: TimeInterval
  let onAdvance: () -> Void
  let onSelect: (Int) -> Void

  /// UIPageControl's measures: an 8 pt dot, 8 pt apart, the running one three dots long.
  @ScaledMetric(relativeTo: .body) private var dot: CGFloat = 8
  /// The dwell spent on `runFor` before the run going now, and when that run began
  /// (`nil` while held). A sheet pauses the clock. A drag starts a fresh dwell.
  @State private var spent: TimeInterval = 0
  @State private var runStart: Date?
  @State private var runFor = -1
  @State private var lastDwellReset = 0
  @State private var isHovered = false
  @State private var scrubbed: Int?

  private struct Run: Equatable {
    let current: Int
    let advances: Bool
    let dwellReset: Int
  }

  /// Off for now (Sasha, 2026-11-10): plain dots, the current one white, no fill running
  /// through it, until the running fill is right on the Mac. The clock still turns.
  static let showsProgress = false

  private var running: CGFloat { Self.showsProgress ? dot * 3 : dot }
  private var gap: CGFloat { dot }

  var body: some View {
    TimelineView(.animation(paused: runStart == nil || !Self.showsProgress)) { context in
      let progress = Self.showsProgress ? fill(at: context.date) : 1
      HStack(spacing: gap) {
        ForEach(0..<count, id: \.self) { index in
          let active = index == shown
          Capsule()
            .fill(.white.opacity(0.35))
            .overlay(alignment: .leading) {
              Capsule()
                .fill(.white)
                .frame(width: active ? max(dot, running * (shown == current || !Self.showsProgress ? progress : 0)) : 0)
                .opacity(active ? 1 : 0)
            }
            .frame(width: active ? running : dot, height: dot)
        }
      }
    }
    .padding(.horizontal, dot)
    .padding(.vertical, dot)
    .background {
      Capsule()
        .fill(.white.opacity(0.14))
        .opacity(isHovered ? 1 : 0)
    }
    .contentShape(Capsule())
    .animation(.smooth(duration: 0.3), value: shown)
    .animation(.easeOut(duration: 0.2), value: isHovered)
    .onHover { isHovered = $0 }
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { value in pick(at: value.location.x) }
        .onEnded { value in
          pick(at: value.location.x)
          scrubbed = nil
        }
    )
    .accessibilityElement()
    .accessibilityLabel(Text("\(shown + 1) / \(count)"))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: onSelect((current + 1) % count)
      case .decrement: onSelect((current - 1 + count) % count)
      @unknown default: break
      }
    }
    .task(id: Run(current: current, advances: advances, dwellReset: dwellReset)) {
      // Lets the run this one replaces count its time first.
      await Task.yield()
      runStart = nil
      // A new title starts its dwell over.
      if runFor != current || lastDwellReset != dwellReset {
        runFor = current
        lastDwellReset = dwellReset
        spent = 0
      }
      guard advances else { heroLog("dwell \(current) held, spent \(spent)"); return }
      let start = Date()
      let title = current
      runStart = start
      heroLog("dwell \(current) runs \(max(dwell - spent, 0)) s")
      try? await Task.sleep(for: .seconds(max(dwell - spent, 0)))
      guard !Task.isCancelled else {
        // Only the time it actually ran counts. Counted on the next run instead, a run
        // whose dots went away (a resize, the window dragged) brought all the time away
        // back with it and turned at once, a title skipped (Sasha, 2026-11-04).
        if runStart == start {
          spent += Date().timeIntervalSince(start)
          runStart = nil
        }
        heroLog("dwell \(title) cancelled, spent \(spent)")
        return
      }
      runStart = nil
      heroLog("dwell \(title) done, advance")
      onAdvance()
    }
  }

  private func fill(at date: Date) -> CGFloat {
    guard dwell > 0 else { return 0 }
    let now = runStart.map { spent + date.timeIntervalSince($0) } ?? spent
    return CGFloat(min(max(now / dwell, 0), 1))
  }

  /// The dot under `x`, in the row's own layout (the running one is wider).
  private func pick(at x: CGFloat) {
    var edge = dot
    var index = count - 1
    for i in 0..<count {
      edge += (i == shown ? running : dot) + gap / 2
      if x < edge { index = i; break }
      edge += gap / 2
    }
    guard index != scrubbed else { return }
    scrubbed = index
    if index != shown { onSelect(index) }
  }
}
#endif

#Preview("Home hero") {
  HomeHeroCarousel(
    hero: HomeHero(
      features: [
        HomeHeroFeature(card: MediaCard(
          id: 1,
          posterURL: "https://m.staticpop.net/poster/item/big/100582.jpg",
          title: "Паук-Нуар",
          imdbRating: 7.8,
          kinopoiskRating: 7.5,
          backdropURL: "https://m.staticpop.net/poster/item/wide/100582.jpg"
        )),
        HomeHeroFeature(card: MediaCard(
          id: 2,
          posterURL: "https://m.staticpop.net/poster/item/big/15042.jpg",
          title: "Баннер",
          backdropURL: "https://m.staticpop.net/poster/item/wide/15042.jpg"
        ))
      ],
      labels: .init(play: "Смотреть", details: "Подробнее", bookmark: "Закладки", next: "Дальше")
    ),
    size: CGSize(width: 1000, height: 560),
    sideInset: 40,
    isCompact: false,
    onPlay: { _ in },
    onDetails: { _ in }
  )
}
#endif

#if !os(tvOS)
/// A keyboard turn of the Home hero, from whatever holds focus in the page: each request
/// has its own id, so the same direction twice is two turns.
public struct HeroStepRequest: Equatable, Sendable {
  public let id: UUID
  public let delta: Int

  public init(delta: Int) {
    self.id = UUID()
    self.delta = delta
  }
}

public extension EnvironmentValues {
  @Entry var heroStepRequest: HeroStepRequest? = nil
}
#endif

#if os(macOS)
/// Whether a sheet hangs over this view's window. SwiftUI has no environment value for it
/// (`controlActiveState` / `appearsActive` also go off for a window that is merely not key),
/// so the window's own sheet notifications say it.
private struct WindowSheetProbe: NSViewRepresentable {
  @Binding var isWindowHeld: Bool

  func makeNSView(context: Context) -> Probe {
    let probe = Probe()
    probe.onChange = { isWindowHeld = $0 }
    return probe
  }

  func updateNSView(_ probe: Probe, context: Context) {
    probe.onChange = { isWindowHeld = $0 }
  }

  final class Probe: NSView {
    var onChange: ((Bool) -> Void)?
    private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observers.forEach(NotificationCenter.default.removeObserver)
      observers = []
      guard let window else { return }
      let center = NotificationCenter.default
      observers.append(center.addObserver(forName: NSWindow.willBeginSheetNotification,
                                          object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.onChange?(true) }
      })
      observers.append(center.addObserver(forName: NSWindow.didEndSheetNotification,
                                          object: window, queue: .main) { [weak self, weak window] _ in
        MainActor.assumeIsolated { self?.onChange?(window.map(Self.isHeld) ?? false) }
      })
      // Not on screen: minimised, hidden, covered, on another Space, the screen locked.
      // An undrawn window cannot finish a turn's scroll, so it does not start one.
      observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                          object: window, queue: .main) { [weak self, weak window] _ in
        MainActor.assumeIsolated { self?.onChange?(window.map(Self.isHeld) ?? false) }
      })
      let current = Self.isHeld(window)
      DispatchQueue.main.async { [weak self] in self?.onChange?(current) }
    }

    /// A sheet over the window, or the window not visible at all.
    static func isHeld(_ window: NSWindow) -> Bool {
      if window.attachedSheet != nil { return true }
#if DEBUG
      // Test runs from a shell start behind other windows: `-PIRATICHeroIgnoreOcclusion YES`.
      if UserDefaults.standard.bool(forKey: "PIRATICHeroIgnoreOcclusion") { return false }
#endif
      return !window.occlusionState.contains(.visible)
    }

    isolated deinit {
      observers.forEach(NotificationCenter.default.removeObserver)
    }
  }
}
#endif

/// Debug trace of the hero's clock and turns (`[HomeHero]` in the console).
@inline(__always)
func heroLog(_ message: @autoclosure () -> String) {
#if DEBUG
  print("[HomeHero] \(String(format: "%.2f", Foundation.Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000))) \(message())")
#endif
}

