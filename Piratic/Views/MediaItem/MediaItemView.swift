import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import PiraticUI
import KinoPubBackend
import PiraticKit
import PiraticLogging
import PiraticMetadata
import PiraticMedia

/// Focus targets owned by the hero. One case per button — SIX of them used to share
/// `heroOther`, which is why tvOS focus froze dead on Play: with multiple sibling
/// views bound to the same `@FocusState` equals-value, the engine has no way to
/// resolve which one is actually focused, and directional moves in and out of the
/// group (including Right into the row, and Down past it) simply stop resolving.
enum MediaItemFocusTarget: Hashable {
  case play
  /// A film's second version, as its own play pill beside Play.
  case playAlternate
  /// The third, when no Trailer pill takes its place.
  case playThird
  /// «+ ещё N» — into the versions rail.
  case moreVersions
  /// The versions rail as a whole (tvOS): what «+ ещё N» focuses. Not a hero control.
  case versionsRail
  case watchlist
  case bookmark
  case watched
  case trailer
  case more
  case download
  case shuffle
  case plot

  /// Hero action-row controls (not the synopsis).
  var isActionControl: Bool {
    switch self {
    case .play, .playAlternate, .playThird, .moreVersions, .watchlist, .bookmark, .watched,
         .trailer, .more, .download, .shuffle:
      return true
    case .plot, .versionsRail:
      return false
    }
  }

  /// Controls that push the player over the page.
  var opensPlayer: Bool {
    switch self {
    case .play, .playAlternate, .playThird, .shuffle, .trailer:
      return true
    case .moreVersions, .versionsRail, .watchlist, .bookmark, .watched, .more,
         .download, .plot:
      return false
    }
  }

  /// The row's main control: labelled Follow when it leads, else Play — whatever Play
  /// reads, Replay included. Focus lands here on opening the page and on coming back
  /// to it (Sasha, 2026-10-03).
  static func entry(promotesFollow: Bool) -> MediaItemFocusTarget {
    promotesFollow ? .watchlist : .play
  }
}

#if os(tvOS)
/// The focus engine's own answer to "is anything focused?". SwiftUI's `@FocusState`
/// only knows the controls bound to it, so `nil` there can mean "a rail card below has
/// focus" as easily as "nothing does" — the hero must not take focus back from the
/// first, and it must not read a menu, alert or cover as the sections either.
enum TVFocusProbe {
  @MainActor static var nothingFocused: Bool {
    focusedItem == nil
  }

  /// Focus sits in a menu, context menu, alert, sheet or cover laid over the page.
  /// Those take `@FocusState` off the hero without moving into the sections, and the
  /// backdrop fades when that is read as the details (Sasha, 2026-10-25).
  @MainActor static var focusedItemIsOverlay: Bool {
    guard let item = focusedItem else { return false }
    return isOverlay(item)
  }

  @MainActor private static var focusedItem: UIFocusItem? {
    guard let window = keyWindow, let system = UIFocusSystem.focusSystem(for: window) else { return nil }
    return system.focusedItem
  }

  @MainActor private static var keyWindow: UIWindow? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
    return windows.first(where: \.isKeyWindow) ?? windows.first
  }

  /// A presentation over the page, not a card in it. Two shapes show up here: the
  /// system's menu and alert live outside the root controller's view (a transition
  /// view on the window), and an over-full-screen cover is inside that view but its
  /// controller is presented. A rail cell is neither.
  @MainActor private static func isOverlay(_ item: UIFocusItem) -> Bool {
    guard let view = item as? UIView, let window = view.window else { return false }
    if let root = window.rootViewController?.view, !view.isDescendant(of: root) {
      return true
    }
    var responder: UIResponder? = view
    while let current = responder {
      if let controller = current as? UIViewController, controllerIsPresented(controller) {
        return true
      }
      if let candidate = current as? UIView, classNameIsOverlay(candidate) {
        return true
      }
      responder = current.next
    }
    return false
  }

  @MainActor private static func controllerIsPresented(_ controller: UIViewController) -> Bool {
    if controller is UIAlertController { return true }
    var cursor: UIViewController? = controller
    while let current = cursor {
      if current.presentingViewController != nil { return true }
      cursor = current.parent
    }
    return false
  }

  /// Private menu and keyboard containers that stay inside the root view. A focused
  /// key is the New Folder alert's keyboard, never a section.
  private static func classNameIsOverlay(_ view: UIView) -> Bool {
    let name = NSStringFromClass(type(of: view))
    return name.contains("ContextMenu") || name.contains("AlertController")
      || name.contains("Keyboard") || name.contains("UIKB")
  }
}
#endif


/// Whether a hero action control may accept input.
///
/// Never applied as `.disabled` — that dimmed the glass and was rejected on
/// device (Sasha, 2026-10-02). Loading is a no-op in the handler instead.
/// Focus must **never** feed this. Steering Down-from-plot by `.disabled`-ing
/// Trailer / Bookmark / More left those controls dim forever whenever
/// `@FocusState` lagged the visual focus, and a disabled `Menu` cannot open
/// bookmarks (Sasha, 2026-10-01). Down → Play is `focusSection` + `defaultFocus`.
enum MediaItemHeroActionAvailability {
  static func isInteractable(isLoading: Bool = false) -> Bool {
    !isLoading
  }
}


/// Whether the hero is on screen, measured by the hero's own frame on iOS and macOS and
/// used for one thing: pausing the ambient trailer once it has scrolled away. An
/// `@Observable` held by reference so the write lands in `MediaItemHeroView` alone and
/// never re-runs this page's body. tvOS does not use it: there the artwork is the stack's
/// backdrop and never scrolls away, so there is no page-wide state to keep.
@Observable
final class MediaItemHeroPhase {
  var isHeroOnScreen = true
  /// What became of the backdrop candidates, keyed by them (`MediaItemHeroView`).
  var backdropOutcome: (key: String, loaded: Bool)?
  /// What became of the blurred poster behind a poster hero, keyed by its URL.
  var washOutcome: (key: String, loaded: Bool)?
  /// What the shared title slot drew, and the logo language it got.
  var titleLogoMark: TitleLogoMark = .empty
  var deliveredLogoLanguage: WorkerArtworkLanguageTag?
  /// How far the window's bars (toolbar, status bar) reach down over the hero. The page
  /// ignores the top safe area so the picture runs under them; the hero's title must not.
  var topChromeInset: CGFloat = 0
  /// The hero has a picture behind its chrome (it loaded), so the toolbar over it goes
  /// dark. Written by the hero once per change.
  var showsPicture = false
  /// Mac: the hero has gone up under the window toolbar, which then names the title,
  /// as Apple Music's artist page does. Written by the hero once per crossing.
  var isHeroPastToolbar = false
  /// The details payload has been on screen for at least one update: from then on the
  /// hero morphs what changes (caption, facts line, button row). The update that brings
  /// the payload snaps — morphing the card's hero into the title's drew both facts lines
  /// and both button rows over each other (2026-11-30). Set by the model.
  var detailsSettled = false
}

struct MediaItemView: View {

  @Environment(ErrorHandler.self) var errorHandler
  @Environment(NavigationState.self) var navigationState
#if os(macOS)
  @Environment(\.openWindow) private var openWindowForSoap4me
#endif
  @EnvironmentObject var authState: AuthState
  @Environment(\.appContext) private var appContext
  /// The Change Images sheet, while open.
  @State private var imagePickerTarget: TitleImagePickerTarget?
  /// The Title IDs form, while open.
  @State private var idsTarget: TitleImagePickerTarget?
  /// A series' Download: the seasons → episodes sheet (`DownloadEpisodesSheet`).
  @State private var showsDownloadSheet = false
  /// «Новая папка» from the «…» menu's «Добавить в папку…».
  @State private var showsNewFolderPrompt = false
  @State private var newFolderName = ""
#if os(iOS) || os(visionOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  /// iPhone: the hero is a centred column with Play and Trailer alone; Bookmarks, the
  /// bell and Download are in the navigation bar and Mark as Watched in «…» (Sasha,
  /// 2026-11-10). The hero reads the same size class (`phoneHeroGrows`).
  private var barCarriesActions: Bool { horizontalSizeClass == .compact }
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  /// Download is in the bar on every iPhone, on its side too: a Pro Max in landscape is
  /// regular width and gets the iPad's row, where Download wrapped onto a line of its own
  /// under Play (Sasha, 2026-12-09).
  private var barCarriesDownload: Bool { barCarriesActions || verticalSizeClass == .compact }
#endif
  /// The hero leaves Download out when the bar has it (iPhone only).
  private var heroDownloadInBar: Bool {
#if os(iOS) || os(visionOS)
    barCarriesDownload
#else
    false
#endif
  }
  @StateObject private var itemModel: MediaItemModel
  /// Shared with the hero (Up → fullscreen, the ambient preview behind the artwork).
  private var trailer: TrailerPreviewModel { itemModel.trailer }
  @Environment(\.openURL) private var openURL
  /// Set by the hero's «+ ещё N»: the versions rail parks on, and focus lands on, the
  /// first version that had no pill.
  @State private var versionsEntry: Int?
  /// Bound by the hero's controls and read by nothing in this body. `.defaultFocus`
  /// takes the binding, not the value, so hero focus moves re-render the hero alone.
  @FocusState private var focus: MediaItemFocusTarget?
  /// Content minY in the page scroll. 0 is the hero. Menu uses it to decide
  /// between returning there and leaving the page.
  @State private var pageScrollMinY: CGFloat = 0
  /// A section the page is asked to scroll to: «Где смотреть», from the magnifying glass
  /// on an episode kino.pub does not have. Cleared once the scroll has run.
  @State private var scrollRequest: String?
  /// An aired episode's magnifying glass pressed: «Где смотреть» opens once the IP address's
  /// country is known (`WhereToWatchPopup`).
  @State private var episodeWhereToWatchRequest = false
  /// `loadHeroEpisodeExtras`.
  @State private var heroEpisodeExtras: [MediaScores.Extra] = []
  /// The page's visible height (non-tvOS).
  @State private var pageHeight: CGFloat = 0
#if !os(tvOS)
  /// The rows under the hero join one frame after it. Built in the same pass as the
  /// hero they made one stall of 0.5–1 s on the Mac (the season rail ~190 ms, the ratings
  /// ~150, the trailers ~100; `-PIRATICPerfWalk`, 2026-12-09); in two the hero shows and
  /// the window answers between them. A page coming back scrolled down builds them at
  /// once, so its place can be found.
  @State private var showsBelowHero = false
#endif
#if os(macOS)
  /// The toolbar's «…» gets its links, Filmix, image and folder items once the page has
  /// settled. AppKit builds a toolbar menu's items together with the window's toolbar
  /// (`updateMenuFormRepresentation`), so a full menu was ~half of the longest stall of
  /// every open (sum of longest stalls over 5 opens 1.9 s → 1.0 s without them; filled
  /// 1.5 s later it is one 50–110 ms stall instead; `-PIRATICPerfWalk`, 2026-12-09).
  /// The watched marks and Remove from Recently Watched are there from the start.
  @State private var overflowMenuFilled = false
  private var fillsOverflowMenu: Bool { overflowMenuFilled }
#else
  private var fillsOverflowMenu: Bool { true }
#endif
  @Environment(\.dismiss) private var dismiss
#if os(macOS)
  /// `.key` when this page's window is the key window again — back from the player
  /// window (paused, still open) or from another app.
  @Environment(\.controlActiveState) private var controlActiveState
#endif
  @AppStorage(CoverArtworkPreferences.languageKey) private var coverLanguage = ""
#if os(tvOS)
  @AppStorage(ArtworkColorBackdropPreference.storageKey)
  private var tvColorBackdrop = ArtworkColorBackdropPreference.isOn
  @State private var tvFetchedPosterColors: ArtworkColors?
#endif
  /// Owns folder state + context-menu wiring for the related-item rows (Similar /
  /// More from Director / More with Actor) as ONE coordinator shared across all of
  /// them — see `MediaItemRelatedRowsSection`. Previously each of those three
  /// shelves created and bound its own `MediaCardMenuCoordinator` independently.
  @StateObject private var relatedRowsMenu = MediaCardMenuCoordinator()
  private let openingBackdropURLs: [URL]
  /// Opened from the Home banner, whose logo was just on screen: the hero shows it as
  /// it is, without the blur-in a card opening gets (Sasha, 2026-12-01).
  private let fromBanner: Bool

  init(openingBackdropURLs: [URL] = [], fromBanner: Bool = false,
       model: @autoclosure @escaping () -> MediaItemModel) {
    self.openingBackdropURLs = openingBackdropURLs
    self.fromBanner = fromBanner
    _itemModel = StateObject(wrappedValue: model())
  }

  var body: some View {
    let _ = PerfCounters.bump("page.body")
    @Bindable var errorHandler = errorHandler
    details
#if !os(tvOS)
      // Over the blurred picture the page is dark, as everything drawn over a title's
      // picture is (`TitlePageBackdropPreference`).
      .modifier(ForcedDarkScheme(isOn: usesBlurredBackdrop))
      // …and its secondary lines (trailer dates, vote counts) look as the hero's
      // «1ч 48 мин» does (Sasha, 2026-12-06).
      .environment(\.secondaryLabelsOverArt, usesBlurredBackdrop)
#endif
      .background(pageBackground)
      // Siri and Apple Intelligence see which title is on screen; Siri Suggestions learn
      // which pages the viewer returns to.
      .titleUserActivity(itemID: itemModel.mediaItemId, name: itemModel.mediaItem.displayTitle)
#if os(tvOS)
      // Behind the page, not in it: the stack's one backdrop shows this title's
      // picture while the hero and the sections scroll over it.
      .pageBackdrop(tvBackdrop)
      .task(id: backdropPlaceholders) { await loadTVPosterColors() }
#endif
      .overlay {
        // Full-page error only when there is nothing to paint. Under a hero drawn from
        // the card the failure sits where the details would be (`detailsFailure`).
        if itemModel.loadFailed && !paintsPage {
          UnavailableView(loadError: itemModel.loadError, isRetrying: itemModel.isRetrying,
                          onRetry: { itemModel.retry() },
                          onSignIn: { authState.requestReauthentication(reason: "title details") })
        } else if !itemModel.itemLoaded && !itemModel.hasPaintedItem {
#if !os(tvOS)
          LoadingIndicatorView(delay: .milliseconds(700))
#endif
        }
      }
      // Top only: on macOS, ignoring horizontal safe area draws under the sidebar and
      // the first episode/poster gets clipped. tvOS/iOS still bleed the hero edge-to-edge.
#if os(macOS)
      .ignoresSafeArea(edges: .top)
      // The synopsis popup as the TV app's panel over the page: the page stays live, a
      // click outside closes it (Sasha, 2026-10-30).
      .hostsInfoPopups()
#elseif os(iOS) || os(visionOS)
      // Edge to edge: the picture runs under the iPad's open sidebar and past the
      // iPhone's notch, the words and the first cards keep clear of both by the page
      // margins measured here (`PageMargins`, Sasha 2026-11-16). Ignoring only the
      // vertical safe area kept the words clear but left them flush against the sidebar,
      // 20 pt where the same page has 40 without it.
      // Not the bottom: the scroll still runs under the tab bar, but it ends above it.
      // Ignoring it too left the scroll no bottom inset, and the footer stayed under the
      // floating tab bar for good (Sasha, 2026-11-29).
      .ignoresSafeArea(edges: [.top, .horizontal])
      .providesPageMargins()
#else
      .ignoresSafeArea()
#endif
#if !os(tvOS)
      // Measured on the full-window frame, which overlaps the bars by exactly this much.
      // Written into `heroPhase`, so only the hero re-reads it.
      .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.top }) { inset in
        itemModel.heroPhase.topChromeInset = inset
      }
#endif
      // Tabs stay visible over the detail page for now (2026-08-09): the hide-on-enter
      // here plus the system's own tab-bar minimize timing was reading as "tabs fade in
      // and out in random places." Revisit properly later; until then, always-on beats
      // unpredictable. See `docs/archive/plans/detail-page-choreography.md`.
      // No navigation bar on this page, on either platform: the artwork runs to the
      // top edge and the title is already spelled out in 100pt over it. What stays is
      // the toolbar itself — Back and the overflow float over the picture.
#if os(iOS) || os(visionOS)
      // One back control. Otherwise the bar draws the chevron and the previous
      // screen's name as two pills over the picture.
      .toolbarRole(.editor)
      // Bare over the picture — no title, no edge effect, no bar — and the system's own
      // bar with the title once the hero has gone under it, as on Mac.
      .modifier(PhoneTitlePageBar(phase: itemModel.heroPhase,
                                  title: itemModel.mediaItem.displayTitle,
                                  forcesDark: usesBlurredBackdrop))
#endif
#if os(macOS)
      // No title over the hero — it spells the name out itself; once the hero has gone
      // under the toolbar, the toolbar takes the name (and the original one under it).
      .modifier(MacTitlePageToolbar(phase: itemModel.heroPhase,
                                    itemID: itemModel.mediaItem.id,
                                    title: itemModel.mediaItem.displayTitle,
                                    subtitle: macToolbarSubtitle,
                                    forcesDark: usesBlurredBackdrop))
#endif
#if os(iOS) || os(visionOS) || os(macOS)
      .toolbar {
#if os(macOS)
        // At the trailing edge, as the TV app's title page has its actions, not beside
        // Back where the split view puts a primary action.
        ToolbarSpacer(.flexible)
#endif
        // A title kino.pub does not have has no library to follow it in or mark it with: its
        // «…» only goes to the title's pages elsewhere (Sasha, 2026-11-30).
        if itemModel.isExternal {
          ToolbarItem(placement: .primaryAction) {
            externalOverflowMenu
          }
        } else {
        ToolbarItemGroup(placement: .primaryAction) {
#if os(macOS)
          // One glass group, the way Notes pairs Share with its «…»: the bell and More,
          // as the iPhone's bar has them; Bookmarks are in the hero's row on both
          // (Sasha, 2026-11-23: the Mac had them the other way round).
          followToolbarButton
#endif
#if os(iOS) || os(visionOS)
          // iPhone: the bell and Download beside «…», in its glass group the way Podcasts
          // and the TV app have them (Sasha, 2026-12-06: Download was only inside «…»);
          // Bookmarks are in the hero's row as on the Home banner.
          if barCarriesActions {
            followToolbarButton
          }
          if barCarriesDownload {
            downloadToolbarButton
          }
#endif
          overflowMenu
        }
        }
      }
#endif
#if os(iOS) || os(visionOS) || os(macOS)
      .newBookmarkFolderPrompt(isPresented: $showsNewFolderPrompt, name: $newFolderName) {
        itemModel.createFolderAndAdd(named: $0)
      }
#endif
#if os(iOS) || os(visionOS)
      // Before the page's own group, so it sits to the left of the bell and «…».
      .modifier(HeroTrailerToolbar(trailer: trailer, phase: itemModel.heroPhase,
                                   showsSound: !barCarriesActions))
#elseif os(macOS)
      .modifier(HeroTrailerToolbar(trailer: trailer, phase: itemModel.heroPhase, showsSound: true))
#endif
      .sheet(item: $imagePickerTarget) { target in
        TitleImagePickerSheet(target: target,
                              images: appContext.metadataService.images,
                              onSaved: { await itemModel.resetLocalCache() },
                              initialKind: TitleImagePickerSheet.launchKind ?? .logo)
      }
#if !os(tvOS)
      .sheet(isPresented: $showsDownloadSheet) {
        DownloadEpisodesSheet(model: itemModel,
                              initialSeason: itemModel.mediaItem.primaryEpisode?.0.number)
      }
#endif
      .sheet(item: $idsTarget) { target in
        TitleIDsSheet(target: target,
                      images: appContext.metadataService.images,
                      knownIDs: knownTitleIDs,
                      knownKind: (itemModel.external?.isSeries ?? itemModel.mediaItem.isSeries) ? "show" : "movie",
                      onSaved: { await itemModel.resetLocalCache() })
      }
#if DEBUG
      // `-PIRATICOpenItem <id> -PIRATICOpenImagePicker logo|backdrop|ids`: screenshots of
      // the Change Images sheet with the live worker catalog, or of the Title IDs form.
      .onChange(of: itemModel.itemLoaded, initial: true) { _, loaded in
        guard loaded, imagePickerTarget == nil, idsTarget == nil else { return }
        // `-PIRATICOpenDownloadSheet YES`: a series' Download sheet, for its screenshots.
        if UserDefaults.standard.bool(forKey: "PIRATICOpenDownloadSheet") {
          downloadPressed()
        } else if UserDefaults.standard.string(forKey: "PIRATICOpenImagePicker") == "ids" {
          imageAdminActions?.onEditIDs()
        } else if TitleImagePickerSheet.launchKind != nil {
          imageAdminActions?.onChangeImages()
        }
      }
#endif
      .task {
        // A model kept for this route (`MediaItemModelCache`) is already loaded: the page
        // comes back as it was instead of fetching again from nothing.
        guard !itemModel.itemLoaded else { return }
        itemModel.fetchData()
      }
      // Back from the player: the page never unmounted, so repaint the rail and the hero
      // from what the player just wrote locally. No-op until the payload has loaded.
      .onAppear {
        itemModel.repaintFromLocalProgress()
        // Navigation already began `page.title`. End on first paint. A
        // re-appear (back from the player) with no open interval is a no-op —
        // it must not stash a leftover that would swallow the next push.
        if itemModel.hasPaintedItem {
          PerfSignpost.endTitleOpen(reason: "painted", id: "\(itemModel.mediaItemId)")
        } else {
          PerfSignpost.beginTitleOpen(id: "\(itemModel.mediaItemId)")
        }
      }
#if os(macOS)
      // The page sits beside the player window and never re-appears; focusing its window
      // is the return. Repaints from local progress only — no request, no-op if unchanged.
      .onChange(of: controlActiveState) { _, state in
        if state == .key { itemModel.repaintFromLocalProgress() }
      }
#endif
      .onChange(of: itemModel.hasPaintedItem) { _, painted in
        if painted {
          PerfSignpost.endTitleOpen(reason: "painted", id: "\(itemModel.mediaItemId)")
        }
      }
      .onDisappear {
        PerfSignpost.cancelTitleOpen(id: "\(itemModel.mediaItemId)")
      }
      .task {
        relatedRowsMenu.bind(errorHandler: errorHandler)
        await relatedRowsMenu.refreshFolders()
      }
      .mediaCardNewFolderAlert(relatedRowsMenu)
      // Ambient muted trailer behind the hero, behind `FeatureFlags.heroAmbientTrailerEnabled`
      // (the guard below is what keeps an off flag from building the player at all):
      // - iPhone / iPad: on by default (Sasha, 2026-11-29); `AmbientVideoPolicy` holds it
      //   for Low Power Mode, Auto-Play Video Previews off, Reduce Motion and Low Data /
      //   cellular.
      // - macOS: off by default — it hitched there.
      // - tvOS: off for now (1C) — video without scrims looked broken; Trailer button
      //   still opens the real player. Revisit when the hero pass lands.
#if !os(tvOS)
      // TVOE's HLS first (Sasha, 2026-12-02), kino.pub's own trailer when TVOE has none
      // (`HeroTrailerSource`).
      .task(id: itemModel.itemLoaded ? itemModel.mediaItemId : nil) {
        guard FeatureFlags.heroAmbientTrailerEnabled, itemModel.itemLoaded else { return }
        let item = itemModel.mediaItem
        let start = ContinuousClock.now
#if os(iOS) || os(visionOS)
        // Autoplay held (Low Power, previews off, Low Data): no TVOE lookup for a preview
        // that may not play — wait for the hold to end, then resolve.
        if !AmbientVideoPolicy.shared.allowsAutoplay {
          for await allowed in AmbientVideoPolicy.shared.$allowsAutoplay.values where allowed { break }
          guard !Task.isCancelled else { return }
        }
#endif
        // A guest's TMDB-only page (stand-in id < 0) asks by its TMDB id.
        let resolved: HeroTrailerStream?
        if let external = ExternalTitle(itemID: item.id) {
          resolved = await HeroTrailerSource.stream(tmdbKey: external.tmdbKey, metadata: appContext.metadataService)
        } else {
          resolved = await HeroTrailerSource.stream(kinopubID: item.id, kinopubTrailer: item.trailerURL,
                                                    metadata: appContext.metadataService)
        }
        try? await Task.sleep(until: start + .seconds(MediaItemHeroView.trailerLeadIn))
        guard let resolved, !Task.isCancelled else { return }
        trailer.displayTitle = item.title
        trailer.start(url: resolved.url, hasSound: resolved.hasSound, resumeAt: resolved.startAt)
      }
#endif
      // `trailer.setActive` lives on `MediaItemHeroView`'s own `onChange` — see
      // `MediaItemHeroPhase` — so this page never reads `heroPhase.isHeroOnScreen`.
      .onAppear {
        trailer.setSuspended(false)
      }
      .onDisappear {
        trailer.setSuspended(true)
      }
#if os(iOS) || os(visionOS)
      // SwiftUI's onDisappear comes only once a swipe Back has finished: the trailer
      // kept playing under the finger (Sasha, 2026-11-30). UIKit's appearance calls
      // come as the swipe starts, and again if it is called off.
      .background {
        AppearanceTransitionProbe(onWillAppear: { trailer.setSuspended(false) },
                                  onWillDisappear: { trailer.setSuspended(true) })
      }
#endif
      // A pick made on another device (or before the cached file): the hero asks again
      // with the title's new edit token (`CoverArtwork.syncWorkerEdits`).
      .onReceive(NotificationCenter.default.publisher(for: CoverArtwork.didRefreshTitle)) { notice in
        guard notice.object as? Int == itemModel.mediaItemId else { return }
        itemModel.localCacheEpoch += 1
      }
      .handleError(state: $errorHandler.state)
      .hudToast($itemModel.hudToast)
      .bookmarkAddedBanner($itemModel.bookmarkBanner) { errorHandler.setError($0) }
      .modifier(VoteChoicePresentation(isPresented: $itemModel.showsVoteChoice,
                                       onVote: { itemModel.vote(up: $0) }))
      .alert("MediaItem_VoteChoice".localized, isPresented: $itemModel.showsVoteConfirm) {
        Button(itemModel.pendingVoteUp ? "Like".localized : "Dislike".localized) {
          itemModel.confirmPendingVote()
        }
        Button("Cancel".localized, role: .cancel) {}
      } message: {
        Text("MediaItem_VoteLocked".localized)
      }
      .alert("MediaItem_VoteCastTitle".localized, isPresented: $itemModel.showsVoteLockedNotice) {
        Button("OK".localized, role: .cancel) {}
      } message: {
        Text("MediaItem_VoteCastBody".localized)
      }
      .alert("Downloads_NoSpaceTitle".localized,
             isPresented: Binding(get: { itemModel.downloadShortage != nil },
                                  set: { if !$0 { itemModel.downloadShortage = nil } }),
             presenting: itemModel.downloadShortage) { shortage in
        if shortage.fitting > 0 {
          Button(String(format: "Downloads_NoSpaceStartFitting".localized, shortage.fitting)) {
            shortage.startFitting()
          }
          Button("Cancel".localized, role: .cancel) {}
        } else {
          Button("OK".localized, role: .cancel) {}
        }
      } message: { shortage in
        Text(shortage.message)
      }
  }

  /// The ids this page already has, for the Title IDs form: kino.pub's IMDb and
  /// Kinopoisk, and the TMDB id the metadata came with.
  private var knownTitleIDs: [String: String] {
    let item = itemModel.mediaItem
    var ids: [String: String] = [:]
    if let imdb = item.imdb, imdb > 0 { ids["imdb"] = TMDBIDFormatter.imdbString(from: imdb) }
    if let kinopoisk = item.kinopoisk, kinopoisk > 0 { ids["kinopoisk"] = String(kinopoisk) }
    if let tmdb = itemModel.externalMetadata.tmdbId {
      ids["tmdb"] = "\(item.isSeries ? "tv" : "movie")/\(tmdb)"
    }
    let metadata = itemModel.externalMetadata
    if let myShows = metadata.myShowsID { ids["myshows"] = String(myShows) }
    if let mal = metadata.malID { ids["mal"] = String(mal) }
    if let wikidata = metadata.wikidataID, !wikidata.isEmpty { ids["wikidata"] = wikidata }
    if let tvmaze = metadata.tvmaze?.id { ids["tvmaze"] = String(tvmaze) }
    if let plex = metadata.plexID, !plex.isEmpty { ids["plex"] = plex }
    if let plexSlug = metadata.plexSlug, !plexSlug.isEmpty { ids["plex_slug"] = plexSlug }
    if let trakt = metadata.traktID, trakt > 0 { ids["trakt"] = String(trakt) }
    if let traktSlug = metadata.traktSlug, !traktSlug.isEmpty { ids["trakt_slug"] = traktSlug }
    // Must and Yandex ids the page's own asks found, before the worker has them in D1.
    if let must = metadata.mustID { ids["must"] = String(must) }
    if let yandex = metadata.yandexObjectID, !yandex.isEmpty { ids["yandex"] = yandex }
    return ids
  }

  /// Change Images and the worker's maintenance actions, for an admin with a token.
  private var imageAdminActions: TitleImageAdminActions? {
    guard paintsPage else { return nil }
    let item = itemModel.mediaItem
    let target = TitleImagePickerTarget(kinopubID: item.id, imdb: item.imdb,
                                        title: item.displayTitle)
    return TitleImageAdminActions.make(
      target: target,
      kinopoisk: item.kinopoisk,
      images: appContext.metadataService.images,
      onChangeImages: { imagePickerTarget = target },
      onEditIDs: { idsTarget = target },
      onArtworkChanged: { await itemModel.resetLocalCache() },
      report: { itemModel.hudToast = $0 }
    )
  }

#if !os(tvOS)
  /// Mark as Watched, as items of More: the plain mark, and for a series the hero's
  /// per-episode and per-season choices beside it.
  @ViewBuilder
  private var watchedMenuItems: some View {
    // The marks need the details (a series' episode, a film's video): until they come
    // the rest of the menu works and this part waits.
    if !itemModel.isWatched, itemModel.itemLoaded {
      if let (season, episode) = itemModel.mediaItem.primaryEpisode {
        // One «Mark as Watched ›» opening the episode, the season and the rest, the way
        // Download is (Sasha, 2026-11-16); the season or episode is each item's subtitle.
        Menu {
          Button {
            itemModel.toggleWatched()
          } label: {
            Label("Mark Episode Watched", systemImage: "checkmark")
            Text(verbatim: EpisodeText(season: season.number, number: episode.number).text(for: .contextMenu))
          }
          Button {
            itemModel.toggleWatched(season: season)
          } label: {
            Label("Mark Season Watched", systemImage: "checkmark.circle")
            Text(verbatim: SeasonText(season.number).formatted(.long))
          }
          Button {
            itemModel.markUnwatchedInSeason(season)
          } label: {
            Label("Mark Unwatched in Season", systemImage: "checkmark.circle")
          }
          Button {
            itemModel.markAllEpisodesWatched()
          } label: {
            Label("Mark All Episodes Watched", systemImage: "checkmark.circle.fill")
          }
        } label: {
          Label("MediaAction_MarkWatchedMenu", systemImage: "checkmark.circle")
        }
      } else {
        Button {
          itemModel.toggleWatched()
        } label: {
          Label("MediaAction_MarkWatchedMenu", systemImage: "checkmark.circle")
        }
      }
      Divider()
    }
  }

#endif

#if os(iOS) || os(visionOS) || os(macOS)
  /// The bell, for a series that can be followed — not while labelled Follow leads the
  /// hero's row (nothing left to play), where it would be said twice.
  @ViewBuilder
  private var followToolbarButton: some View {
    let _ = PerfCounters.bump("page.toolbar")
    let item = itemModel.mediaItem
    // From the first frame: the listing names the type, and the library knows whether it
    // is followed (Sasha, 2026-12-01: the bell came with the details and pushed «…» over).
    if item.isEpisodic,
       !MediaItemHeroView.promotesFollow(mediaItem: item,
                                         awaitedEpisodeAirDate: itemModel.awaitedEpisodeAirDate,
                                         canFollow: true) {
      Button {
        itemModel.toggleWatchlist()
      } label: {
        Label(MediaActionCopy.followTitle(isFollowing: itemModel.isInWatchlist),
              systemImage: itemModel.isInWatchlist ? "bell.fill" : "bell")
      }
#if os(macOS)
      .help(MediaActionCopy.followTitle(isFollowing: itemModel.isInWatchlist))
#endif
    }
  }

#endif

#if os(iOS) || os(visionOS)
  /// A series' «Download New Episodes» switch in «…»: Download itself is the bar's own
  /// button beside it (`downloadToolbarButton`), not said twice.
  @ViewBuilder
  private var downloadMenuItems: some View {
    if itemModel.downloadPhase != nil, itemModel.mediaItem.isSeries,
       !(itemModel.mediaItem.seasons ?? []).isEmpty {
      Toggle(isOn: AutoDownloads.shared.binding(for: itemModel.mediaItemId)) {
        Label("Download New Episodes", systemImage: "arrow.down.circle.dotted")
      }
      Divider()
    }
  }

  /// iPhone's Download in the bar, left of «…»: a series opens the seasons and episodes
  /// sheet, as the hero's Download does on iPad and the Mac; a film starts, pauses or
  /// continues, and once on the device offers to delete it. From the first frame, so the
  /// group does not grow under the finger when the details arrive.
  @ViewBuilder
  private var downloadToolbarButton: some View {
    if let phase = itemModel.downloadPhase {
      let isSeries = itemModel.mediaItem.isSeries && !(itemModel.mediaItem.seasons ?? []).isEmpty
      if phase == .downloaded, !isSeries {
        Menu {
          Button(role: .destructive) {
            itemModel.deleteCurrentDownload()
          } label: {
            Label("Delete Download", systemImage: "trash")
          }
          .systemDestructiveTint()
        } label: {
          ToolbarDownloadLabel(phase: phase, mediaItem: itemModel.mediaItem)
        }
      } else {
        Button {
          if isSeries {
            showsDownloadSheet = true
          } else if case .downloading = phase {
            itemModel.pauseCurrentDownload()  // pauses, or continues a paused one
          } else if phase != .preparing {
            itemModel.startCurrentDownload()
          }
        } label: {
          ToolbarDownloadLabel(phase: phase, mediaItem: itemModel.mediaItem)
        }
      }
    }
  }

#endif

#if os(iOS) || os(visionOS) || os(macOS)
  /// The page's secondary actions, in the one place a platform with a toolbar puts
  /// them. Same list the tvOS hero shows in its overflow circle.
  private var overflowMenu: some View {
    Menu { DeferredMenuContent {
#if os(macOS)
      watchedMenuItems
      // The Mac's row has no «…» of its own either: the title's pages elsewhere — Кинопаб,
      // TMDB, IMDb and the rest — are here, as on the phone and on a title Кинопаб lacks.
      if fillsOverflowMenu {
        titleLinksMenu
      }
#elseif os(iOS) || os(visionOS)
      // iPad: the Mac's «…» — Mark as Watched here, Download in the hero's row (Sasha,
      // 2026-11-16: the menu differed). iPhone adds Download, its row has no room.
      watchedMenuItems
      if barCarriesDownload {
        downloadMenuItems
      }
#endif
#if os(iOS) || os(visionOS)
      // The phone's row has no «…» of its own: the title's pages elsewhere, kino.pub's
      // first, are here — from the first frame, the listing has the ids (Sasha, 2026-12-01).
      if barCarriesActions {
        titleLinksMenu
      }
#endif
      if fillsOverflowMenu {
        filmixMenu
        lampacMenu
        if let imageAdminActions {
          TitleImageAdminMenuItems(actions: imageAdminActions)
          Divider()
        }
      }
      MediaItemOverflowMenu(isSeries: itemModel.mediaItem.isSeries,
                            isWatched: itemModel.isWatched,
                            isBookmarked: itemModel.isBookmarked,
                            onWatchedToggle: { itemModel.toggleWatched() },
                            onClearFromContinueWatching: { itemModel.clearFromContinueWatching() },
                            onBrowseWatchlist: { Self.openWatchlist(navigationState) })
      if !itemModel.isExternal, fillsOverflowMenu {
        addBookmarkToMenu
      }
    }} label: {
#if os(macOS)
      // A film has no bell beside it, so this «…» stands alone in its glass as the
      // external one does, and stayed black over the dark page beside white Back /
      // Forward (Sasha, 2026-12-10). Beside the bell the label is white either way.
      LoneMenuLabel(phase: itemModel.heroPhase, overDarkPage: usesBlurredBackdrop) {
        Label("More", systemImage: "ellipsis")
      }
#else
      Label("More", systemImage: "ellipsis")
#endif
    }
#if os(macOS)
    .menuIndicator(.hidden)
    .help("More")
    .task {
      guard !overflowMenuFilled else { return }
      try? await Task.sleep(for: .seconds(1.5))
      overflowMenuFilled = true
    }
#endif
    // Never greyed out while the details load: what it holds works from the card's copy,
    // and what needs the details waits for them inside (Sasha, 2026-12-01).
  }
#endif

#if os(iOS) || os(visionOS) || os(macOS)
  /// Safari's «Add Bookmark to…»: the folders the hero's Bookmarks no longer opens on a
  /// press (it adds to «Закладки» at once), checkmarked, then «Новая папка».
  private var addBookmarkToMenu: some View {
    Menu {
      Section {
        if itemModel.folders.isEmpty {
          Text("No bookmark folders yet")
        } else {
          ForEach(itemModel.folders, id: \.id) { folder in
            Toggle(isOn: Binding(
              get: { itemModel.folderIDsContainingItem.contains(folder.id) },
              set: { _ in itemModel.toggleFolder(folder) }
            )) {
              Text(folder.title)
            }
          }
        }
      } header: {
        Text("Bookmarks")
      }
      Button {
        newFolderName = ""
        showsNewFolderPrompt = true
      } label: {
        Label("New Folder", systemImage: "folder.badge.plus")
      }
    } label: {
      Label("Add Bookmark to…", systemImage: "folder.badge.plus")
    }
  }
#endif

#if os(iOS) || os(visionOS) || os(macOS)
  /// «Перейти в ›»: kino.pub, TMDB, IMDb and the rest, as the hero's own «…» has it.
  @ViewBuilder
  private var titleLinksMenu: some View {
    let item = itemModel.mediaItem
    // A concert's music pages (MusicBrainz, setlist.fm, Apple Music…) after the title's own.
    let links = TitleLinks.links(metadata: itemModel.externalMetadata, isSeries: item.isEpisodic,
                                 imdbID: item.imdb, kinopubID: item.id)
      + (itemModel.concertMusic?.links ?? []).map { SeasonLinks.Link(name: $0.name, url: $0.url) }
    if !links.isEmpty {
      Menu {
        ForEach(links) { link in
          Button(link.name) { openURL(link.url) }
        }
      } label: {
        Label("Go To", systemImage: "arrow.up.forward")
      }
      Divider()
    }
  }
#endif

#if os(iOS) || os(visionOS) || os(macOS)
  /// «…» on a title kino.pub does not have: «Перейти в» — TMDB from the start, IMDb, Trakt,
  /// Кинопоиск and the rest as the sources name them.
  private var externalOverflowMenu: some View {
    Menu {
      // A submenu like «Ещё», not a section: with every id of the title the list is long
      // (Sasha 2026-12-06).
      if !externalLinks.isEmpty {
        Menu {
          ForEach(externalLinks) { link in
            Button(link.name) { openURL(link.url) }
          }
        } label: {
          Label("Go To", systemImage: "arrow.up.forward")
        }
      }
      filmixMenu
      lampacMenu
      // Change Images, Title IDs and the worker's actions work by the page's stand-in id: the
      // worker keeps this title's picks by it (Sasha, 2026-12-04: «куда пропали кнопки сменить
      // изображение»). Nothing without an admin token.
      if let imageAdminActions {
        Divider()
        TitleImageAdminMenuItems(actions: imageAdminActions)
      }
    } label: {
#if os(macOS)
      LoneMenuLabel(phase: itemModel.heroPhase, overDarkPage: usesBlurredBackdrop) {
        Label("More", systemImage: "ellipsis")
      }
#else
      Label("More", systemImage: "ellipsis")
#endif
    }
#if os(macOS)
    .menuIndicator(.hidden)
    .help("More")
#endif
  }

  /// «Смотреть на Filmix» for a film Filmix carries surely: one voice plays at once, more
  /// open a submenu (Russian first). Series play from the episode menus instead.
  @ViewBuilder
  private var filmixMenu: some View {
    let files = itemModel.filmixFiles()
    if !files.isEmpty {
      if files.count == 1 {
        Button { playFromFilmix(translation: nil) } label: {
          Label("MediaItem_FilmixPlay", systemImage: "play.tv")
        }
      } else {
        Menu {
          ForEach(Array(files.enumerated()), id: \.offset) { _, file in
            Button(file.displayName) { playFromFilmix(translation: file.translation) }
          }
        } label: {
          Label("MediaItem_FilmixPlay", systemImage: "play.tv")
        }
      }
      Divider()
    }
  }

  /// «Смотреть через Lampac» for a film the viewer's Lampac server has sources for: «Любой
  /// источник» tries them in order, below it each source by Lampac's name.
  @ViewBuilder
  private var lampacMenu: some View {
    let balancers = itemModel.lampacFilmBalancers
    if !balancers.isEmpty {
      Menu {
        Button("MediaItem_LampacAny") { playFromLampac(nil) }
        Divider()
        ForEach(balancers, id: \.self) { balancer in
          Button(balancer.name) { playFromLampac(balancer) }
        }
      } label: {
        Label("MediaItem_LampacPlay", systemImage: "play.tv")
      }
      Divider()
    }
  }

  private var externalLinks: [SeasonLinks.Link] {
    let item = itemModel.mediaItem
    var links = TitleLinks.links(metadata: itemModel.externalMetadata,
                                 // The stand-in has no seasons: its kind is the TMDB one (Shakedown went to /movie/, 404).
                                 isSeries: itemModel.external?.isSeries ?? item.isSeries, imdbID: item.imdb)
    if !links.contains(where: { $0.name == "TMDB" }), let url = itemModel.external?.tmdbPageURL {
      links.insert(SeasonLinks.Link(name: "TMDB", url: url), at: 0)
    }
    links += (itemModel.concertMusic?.links ?? []).map { SeasonLinks.Link(name: $0.name, url: $0.url) }
    return links
  }
#endif

  /// TMDB's first trailer on the title page, for the hero's Trailer on a title kino.pub does
  /// not have (no kino.pub trailer to play there).
  private var externalTrailer: TrailerRef? {
    titlePageVideos.first { $0.type.caseInsensitiveCompare("Trailer") == .orderedSame } ?? titlePageVideos.first
  }

  /// The page draws from the card's copy of the title at once — the banner or the
  /// poster it was opened from already has the title, the plot, the logo and the
  /// backdrop at the same URLs — and fills in what only the details call knows (seasons,
  /// the episode on Play, the trailer) in place. It used to wait for that call behind a
  /// loader and then fade the whole page in (tvOS, Sasha 2026-11-05). iOS and macOS
  /// waited until 2026-11-08, and a failed details call left them an empty page.
  private var paintsPage: Bool {
    itemModel.itemLoaded || itemModel.hasPaintedItem
  }

  @ViewBuilder
  private var details: some View {
    if paintsPage {
      scrollDetails
        // `.userInitiated`: the default `.automatic` is only a hint, and tvOS otherwise
        // takes the topmost focusable element. The hero also names the same control in
        // its `.task` — Follow when it leads, else Play.
        .defaultFocus($focus, entryFocus, priority: .userInitiated)
    } else {
#if os(tvOS)
      // The failure is drawn over this (the overlay above); a spinner under it showed
      // through the error text.
      if itemModel.loadFailed {
        Color.clear
      } else {
        LoadingIndicatorView(delay: .milliseconds(700))
      }
#else
      Color.clear
#endif
    }
  }

  private var entryFocus: MediaItemFocusTarget {
    .entry(promotesFollow: MediaItemHeroView.promotesFollow(
      mediaItem: itemModel.mediaItem,
      awaitedEpisodeAirDate: itemModel.awaitedEpisodeAirDate,
      canFollow: true
    ))
  }

  /// One native vertical scroll: the hero and the sections below are one view and focus
  /// graph, and the focus engine scrolls it. The only scroll this page
  /// asks for itself is back to the top whenever a hero control takes focus: the hero's
  /// controls sit at its bottom edge, and left alone the engine nudges the page just far
  /// enough to frame whichever one was focused (the same drift Plozz corrects the same
  /// way). Below the hero there is nothing to correct and nothing is written.
  ///
  /// On tvOS the artwork is not in this scroll at all: it is the navigation stack's one
  /// backdrop (`pageBackdrop`), screen-sized and still at any depth. On iOS and macOS it
  /// is the hero's own `.background` and scrolls away with it. Either way the page keeps
  /// no fold state, no scroll target behaviour and no scroll-driven layer, which is what
  /// used to re-render every shelf on each hero↔section move.
  private var scrollDetails: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: MediaItemLayout.pageSpacing) {
          MediaItemHeroView(mediaItem: itemModel.mediaItem,
                            focus: $focus,
                            trailer: trailer,
                            phase: itemModel.heroPhase,
                            linkProvider: itemModel.linkProvider,
                            isWatched: itemModel.isWatched,
                            isBookmarked: itemModel.isBookmarked,
                            folders: itemModel.folders,
                            folderIDsContainingItem: itemModel.folderIDsContainingItem,
                            onWatchedToggle: { itemModel.toggleWatched() },
                            onSeasonWatchedToggle: { itemModel.toggleWatched(season: $0) },
                            onFolderToggle: { itemModel.toggleFolder($0) },
                            onCreateFolder: { itemModel.createFolderAndAdd(named: $0) },
                            onBookmarkTap: { itemModel.toggleBookmark() },
                            onClearFromContinueWatching: { itemModel.clearFromContinueWatching() },
                            onBrowseWatchlist: { Self.openWatchlist(navigationState) },
                            isInWatchlist: itemModel.isInWatchlist,
                            onToggleWatchlist: { itemModel.toggleWatchlist() },
                            awaitedEpisodeAirDate: itemModel.awaitedEpisodeAirDate,
                            primaryEpisodeSchedule: itemModel.primaryEpisodeSchedule,
                            seasonLabels: itemModel.seasonLabels,
                            downloadPhase: itemModel.downloadPhase,
                            downloadInBar: heroDownloadInBar,
                            // A series asks which episodes, as the TV app does; a film
                            // starts at once.
                            onDownload: { downloadPressed() },
                            onPauseDownload: {
                              if itemModel.mediaItem.isSeries { showsDownloadSheet = true }
                              else { itemModel.pauseCurrentDownload() }
                            },
                            onDeleteDownload: { itemModel.deleteCurrentDownload() },
                            onDownloadSeason: { itemModel.downloadSeason($0) },
                            onDownloadUnwatchedInSeason: { itemModel.downloadUnwatchedInSeason($0) },
                            onDownloadAllEpisodes: { itemModel.downloadAllEpisodes() },
                            onMarkUnwatchedInSeason: { itemModel.markUnwatchedInSeason($0) },
                            onMarkAllEpisodesWatched: { itemModel.markAllEpisodesWatched() },
                            titleLogoURL: itemModel.heroLogoURL,
                            titleLogoRequestKind: itemModel.heroLogoRequestKind,
                            titlePartnerLine: itemModel.heroTitlePartnerLine,
                            preferredBackdropURL: itemModel.heroBackdropURL,
                            openingBackdropURLs: openingBackdropURLs,
                            logoBlursIn: !fromBanner,
                            localCacheEpoch: itemModel.localCacheEpoch,
                            ageRating: itemModel.externalMetadata.ageRating,
                            externalMetadata: itemModel.externalMetadata,
                            externalMetadataLoaded: itemModel.heroLogoResolved,
                            onShowMoreVersions: { showMoreVersions() },
                            onFocusEntered: {
                              withAnimation(.easeInOut(duration: 0.4)) {
                                proxy.scrollTo(Self.heroAnchor, anchor: .top)
                              }
                            },
                            ensureBookmarkFoldersLoaded: {
                              await itemModel.ensureBookmarkFoldersLoaded()
                            },
                            imageAdmin: imageAdminActions,
                            onEpisodeInfo: itemModel.mediaItem.seasons?.isEmpty == false
                              ? { [itemModel] id in itemModel.seasonsRail.episodeInfoRequest = id }
                              : nil,
                            isExternalTitle: itemModel.isExternal,
                            watchOffers: itemModel.watchOffers,
                            watchCountry: itemModel.watchCountry,
                            kinoPubCatalogID: itemModel.kinoPubCatalogID,
                            kinoPubConnected: authState.userState == .authorized,
                            requestedWatchCountry: itemModel.requestedWatchCountry,
                            watchOffersLoading: itemModel.watchOffersLoading,
                            selectWatchCountry: { [itemModel] code in itemModel.selectWatchCountry(code) },
                            openWhereToWatch: { [itemModel] ip in itemModel.openWhereToWatch(ipCountry: ip) },
                            openKinoPub: openKinoPub,
                            isUnreleasedTitle: itemModel.isUnreleased,
                            upcomingReleaseText: itemModel.upcomingReleaseText,
                            externalTrailer: itemModel.isExternal ? externalTrailer : nil,
                            ratingsTotal: heroRatingsTotal,
                            onShowRatings: showRatingsAction,
                            episodeExtras: heroEpisodeExtras,
                            pageHeight: pageHeight)
            .id(Self.heroAnchor)
            .task(id: heroEpisodeKey) { await loadHeroEpisodeExtras() }
#if os(tvOS)
            // Screen height minus a peek strip: the slice of the first section showing
            // under the hero at rest is what says there is more below.
            .containerRelativeFrame(.vertical, alignment: .topLeading) { length, _ in
              length * MediaItemLayout.heroFraction
            }
            // Apple's tvOS layout guidance: without a full-width focus section on the
            // header, Up from the right side of the shelves below can miss it or jump
            // to the tab bar, because the engine searches straight up.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .focusSection()
#endif

          if itemModel.loadFailed {
            detailsFailure
          }

#if os(tvOS)
          contentSections
#else
          if showsBelowHero || itemModel.scrollMemory.y > 1 {
            contentSections
          }
#endif
        }
#if !os(tvOS)
        .task {
          guard !showsBelowHero else { return }
          // After the hero's first frame is on screen, not in the same transaction.
          await Task.yield()
          try? await Task.sleep(for: .milliseconds(16))
          showsBelowHero = true
        }
#endif
        .onChange(of: scrollRequest) { _, anchor in
          guard let anchor else { return }
          withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(anchor, anchor: .top) }
          scrollRequest = nil
        }
#if os(tvOS)
        .background {
          // Inside the scroll, so the anchor's enclosing scroll view is this page's: in
          // the ScrollView's own background it was a sibling of it, never found the
          // page, and Menu on a card fell to SwiftUI with no offset and closed the title.
          DetailPageMenuAnchor(onMenu: { menuReturnsToHero(proxy, belowHero: true) })
        }
        // tvOS Menu reads it (`menuReturnsToHero`). Elsewhere nothing does, and a
        // preference rewritten on every scrolled frame was pure per-frame graph work.
        .background {
          GeometryReader { geo in
            Color.clear.preference(
              key: PageScrollOffsetKey.self,
              value: geo.frame(in: .named(MediaItemLayout.scrollSpace)).minY
            )
          }
        }
#endif
//        .padding(.bottom, MediaItemLayout.bottomPadding)
      }
      // Clear over the blurred picture, which then stays put behind the scrolling page.
      .background(usesBlurredBackdrop ? Color.clear : Color.Piratic.background)
      .coordinateSpace(name: MediaItemLayout.scrollSpace)
#if !os(tvOS)
      // The window's height, for the hero's synopsis lines (`pageHeight`).
      .onGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded() }) { pageHeight = $0 }
#endif
#if os(tvOS)
      .onPreferenceChange(PageScrollOffsetKey.self) { pageScrollMinY = $0 }
      .onExitCommand {
        // A hero control has focus: this is the hero, Menu closes the title. Decided by
        // focus, not by the remembered scroll offset — that offset went stale after the
        // scroll back up, and Menu on Play then scrolled to where the page already was
        // instead of closing it (UI test, 2026-11-17).
        FocusLog.decision("menu (SwiftUI): focus=\(focus.map { "\($0)" } ?? "nil") offset=\(DetailPageMenu.focusedPageOffset().map { "\(Int($0))" } ?? "nil")")
        if let focus, focus != .versionsRail {
          FocusLog.decision("menu (SwiftUI): at the hero, dismiss")
          dismiss()
        } else if !menuReturnsToHero(proxy) {
          FocusLog.decision("menu (SwiftUI): not below the hero, dismiss")
          dismiss()
        }
      }
#endif
#if !os(tvOS)
      // Where the page was, kept by its model: coming back to the section finds it
      // there (`MediaItemModelCache`).
      .environment(\.scrollMemory, itemModel.scrollMemory)
      .remembersScroll()
#endif
#if os(tvOS)
      // A focused card's lift and a focused button's scale are drawn outside their
      // frames; the page's own edges must not cut them.
      .scrollClipDisabled()
#endif
    }
  }

  /// The details call failed under a hero painted from the card: what went wrong and
  /// Try Again (or Sign In when the session is dead), where the seasons and the rest
  /// would be. Its own focus section, so the remote can always reach the button from
  /// the hero.
  private var detailsFailure: some View {
    UnavailableView(loadError: itemModel.loadError, isRetrying: itemModel.isRetrying,
                    onRetry: { itemModel.retry() },
                    onSignIn: { authState.requestReauthentication(reason: "title details") })
    .frame(maxWidth: .infinity)
#if os(tvOS)
    .focusSection()
#endif
  }

  private struct PageScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
      value = nextValue()
    }
  }

  private static let heroAnchor = "media-item-hero"
  private static let whereToWatchAnchor = "media-item-where-to-watch"
  private static let versionsAnchor = "media-item-versions"
  private static let ratingsAnchor = "media-item-ratings"
  private static let ratingsAnchorMargin: CGFloat = 96

  /// The hero's episode and whether the title's ids are in: its MyShows' and soap4.me's
  /// scores are asked for again when either changes.
  private var heroEpisodeKey: String {
    guard let schedule = itemModel.primaryEpisodeSchedule else { return "" }
    return "\(schedule.seasonNumber)x\(schedule.episodeNumber)-\(itemModel.heroLogoResolved)"
  }

  /// MyShows' and soap4.me's scores of the hero's episode, as its Info shows them
  /// (Sasha, 2026-12-02).
  private func loadHeroEpisodeExtras() async {
    guard let schedule = itemModel.primaryEpisodeSchedule else {
      heroEpisodeExtras = []
      return
    }
    async let myShows = itemModel.myShowsEpisode(season: schedule.seasonNumber, episode: schedule.episodeNumber)
    async let soap = itemModel.soap4meEpisode(season: schedule.seasonNumber, episode: schedule.episodeNumber)
    var extras: [MediaScores.Extra] = []
    if let info = await myShows, let rating = info.rating, rating > 0 {
      extras.append(.init(source: .myShows, score: rating * 2, votes: info.votes))
    }
    if let info = await soap, let rating = info.rating, rating > 0 {
      extras.append(.init(source: .soap4me, score: rating, votes: info.votes))
    }
    guard !Task.isCancelled else { return }
    heroEpisodeExtras = extras
  }

  private var ratingsSection: some View {
    MediaItemRatingsSection(mediaItem: itemModel.mediaItem,
                            externalMetadata: itemModel.externalMetadata,
                            likeCount: itemModel.likeCount,
                            dislikeCount: itemModel.dislikeCount,
                            myVote: itemModel.myVote,
                            onVote: { itemModel.askToConfirmVote(up: $0) },
                            showsHeader: true)
  }

  /// The «Оценки и рецензии» header's count, for the hero's badge after the scores.
  private var heroRatingsTotal: Int {
#if os(tvOS)
    0
#else
    guard !itemModel.isUnreleased else { return 0 }
    return RatingSources.summaries(for: itemModel.mediaItem,
                                   metadata: itemModel.externalMetadata,
                                   likeCount: itemModel.likeCount,
                                   dislikeCount: itemModel.dislikeCount).total
#endif
  }

  /// The hero's «323K» scrolls down to «Оценки и рецензии» (Sasha, 2026-12-01).
  private var showRatingsAction: (() -> Void)? {
#if os(tvOS)
    nil
#else
    itemModel.isUnreleased ? nil : { scrollRequest = Self.ratingsAnchor }
#endif
  }

#if os(tvOS)
  /// Menu below the hero scrolls back to it and asks the button-row guide for the
  /// entry control. At the hero the press is declined so the stack pops. Nothing
  /// here writes `@FocusState` — that assignment left the card below visually focused.
  private func menuReturnsToHero(_ proxy: ScrollViewProxy, belowHero: Bool = false) -> Bool {
    let offset = DetailPageMenu.focusedPageOffset() ?? -pageScrollMinY
    guard belowHero || offset >= 40 else { return false }
    FocusLog.decision("menu: back up to the hero (from \(belowHero ? "the sections" : "SwiftUI"), offset=\(Int(offset)))")
    NotificationCenter.default.post(name: .rivuletSeasonRailPrepareForHero, object: nil)
    // Focus goes to the entry control when the scroll back has arrived — the end of the
    // animation, not a guessed 0.5 s. A UIKit request made at once, with the hero still
    // off screen under a card, did not land (round 5, 2026-11-17).
    withAnimation(.easeInOut(duration: 0.45)) {
      proxy.scrollTo(Self.heroAnchor, anchor: .top)
    } completion: {
      guard !HeroEntryFocus.request() else { return }
      FocusLog.decision("menu: the UIKit request missed, @FocusState takes the entry control")
      focus = entryFocus
    }
    return true
  }
#endif

  /// The hero's Download: a series opens the seasons and episodes sheet, a film starts.
  private func downloadPressed() {
    if itemModel.mediaItem.isSeries, !(itemModel.mediaItem.seasons ?? []).isEmpty {
      showsDownloadSheet = true
    } else {
      itemModel.startCurrentDownload()
    }
  }

  /// «+ ещё N»: park the rail on the first version without a pill, then hand it focus —
  /// a turn later, so the rail has its entry before the engine asks for it.
  /// Off tvOS the rail is no focus target (the binding is tvOS-only), so the press did
  /// nothing on the Mac (Sasha, 2026-12-09): the page scrolls to the rail instead.
  private func showMoreVersions() {
    versionsEntry = firstVersionWithoutPill
#if os(tvOS)
    Task { @MainActor in
      focus = .versionsRail
    }
#else
    scrollRequest = Self.versionsAnchor
#endif
  }

  /// The film's versions / the concert's videos, the first row under the hero.
  private var versionsRail: some View {
    VersionsRailView(variants: itemModel.mediaItem.playbackVariants,
                     linkProvider: itemModel.linkProvider,
                     stillURL: itemModel.mediaItem.posters.wideURL ?? verticalCover(itemModel.mediaItem.posters.medium),
                     showsChrome: true,
                     titleKey: itemModel.mediaItem.presentation.videosRailTitleKey,
                     entryVariantID: versionsEntry)
  }

  /// Where «+ ещё N» lands: the first version the hero had no pill for.
  private var firstVersionWithoutPill: Int? {
    let variants = itemModel.mediaItem.playChoices
    let limit = MediaActionCatalog.versionPillLimit(showsTrailer: itemModel.mediaItem.trailerURL != nil)
    return variants.indices.contains(limit) ? variants[limit].id : nil
  }

  /// Real seasons, or — under `FeatureFlags.fakeSeasonsOnMovies` — a fabricated one for
  /// titles that have none. **Temporary diagnostic, delete with the flag.**
  private var seasonsForDisplay: [Season]? {
    if let real = itemModel.mediaItem.seasons, !real.isEmpty { return real }
    if let external = itemModel.externalSeasons { return external }
    guard FeatureFlags.fakeSeasonsOnMovies, itemModel.itemLoaded else { return nil }
    return Self.probeSeason(for: itemModel.mediaItem).map { [$0] }
  }

  /// One season of six unplayable episodes reusing the title's own artwork, so the rail
  /// renders at realistic size. **Temporary diagnostic, delete with the flag.**
  ///
  /// `EpisodeWatching` / `SeasonWatching` are `Codable` structs whose memberwise init is
  /// internal to `KinoPubBackend`, so they are decoded from literals here rather than
  /// widening those models' API for a throwaway probe.
  private static func probeSeason(for item: MediaItem) -> Season? {
    func decoded<T: Decodable>(_ json: String) -> T? {
      try? JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
    guard let seasonWatching: SeasonWatching = decoded(#"{"status":-1}"#) else { return nil }

    let still = item.posters.wideURL ?? CoverArtwork.resolve(
      url: item.posters.medium, kinopoiskID: item.kinopoisk)
    let episodes: [Episode] = (1...6).compactMap { number in
      // Two watched, one mid-progress, rest fresh — enough states to see the rail's chrome.
      let status = number <= 2 ? 1 : -1
      let time = number == 3 ? 600 : 0
      guard let watching: EpisodeWatching = decoded(#"{"status":\#(status),"time":\#(time)}"#)
      else { return nil }
      return Episode(id: item.id * 1000 + number,
                     title: "Probe episode \(number)",
                     thumbnail: still,
                     duration: 60 * 42,
                     tracks: 1,
                     number: number,
                     ac3: 0,
                     audios: [],
                     watched: number <= 2 ? 1 : 0,
                     watching: watching,
                     subtitles: [],
                     files: [])
    }
    guard !episodes.isEmpty else { return nil }
    return Season(id: item.id * 1000,
                  title: "Probe season",
                  number: 1,
                  watching: seasonWatching,
                  episodes: episodes)
  }

  /// Between the playable rail and the sections under it. On tvOS both are TVUIKit rows that
  /// carry their own gap below them, as Home's rows do; the stack's spacing on top of that
  /// made the gap under the episodes half as tall again as every other (Sasha, 2026-10-11).
  private var contentSpacing: CGFloat {
#if os(tvOS)
    FeatureFlags.tvDetailSections ? 0 : MediaItemLayout.sectionSpacing
#else
    MediaItemLayout.sectionSpacing
#endif
  }

  /// TMDB's videos for the rail: the app's language, English, the original — in that
  /// order, the removed ones dropped (`MediaItemModel.titlePageVideos`).
  private var titlePageVideos: [TrailerRef] { itemModel.titlePageVideos }

  private var trailerEntriesEmpty: Bool {
    !itemModel.itemLoaded
      || TrailersRailView.entries(item: itemModel.mediaItem, videos: titlePageVideos).isEmpty
  }

  /// The magnifying glass on an aired episode kino.pub does not have opens the hero's
  /// «Где смотреть» popup with its countries' switch (Sasha, 2026-12-07: it scrolled down to
  /// the section) — only while there is something to list. On tvOS the card keeps its toast.
  private var findElsewhereAction: (() -> Void)? {
#if os(tvOS)
    nil
#else
    guard itemModel.watchOffers?.isEmpty == false else { return nil }
    return { episodeWhereToWatchRequest = true }
#endif
  }

  /// The press waits for the IP lookup: the glyph is a spinner meanwhile.
  private var findElsewhereWaits: Bool {
#if os(tvOS)
    false
#else
    WhereToWatchPopup.waits(episodeWhereToWatchRequest)
#endif
  }

  /// kino.pub's row in «Где смотреть»: its page signed in, the sign-in otherwise.
  private var openKinoPub: (Int) -> Void {
    { [navigationState, authState] id in
      if authState.userState == .authorized {
        navigationState.push(Route.detailsById(id))
      } else {
        SourceConnection.shared.connectKinoPub()
      }
    }
  }

  @ViewBuilder
  private var contentSections: some View {
    VStack(alignment: .leading, spacing: contentSpacing) {
      if let seasons = seasonsForDisplay, !seasons.isEmpty {
        // The seasons kino.pub lacks before the announced one, each as a season of its own.
        SeasonsRailView(seasons: seasons + SeasonsRailView.gapSeasons(after: seasons,
                                                                      metadata: itemModel.externalMetadata),
                        memory: itemModel.seasonsRail,
                        linkProvider: itemModel.linkProvider,
                        seriesTitle: itemModel.mediaItem.displayTitle,
                        showsChrome: true,
                        openingEpisodeID: itemModel.mediaItem.primaryEpisode?.episode.id,
                        awaitsNextEpisode: itemModel.awaitedEpisodeAirDate != nil,
                        awaitsEpisodeGrid: !itemModel.episodeGridSettled,
                        onUnavailableSelected: { message, systemImage in
                          itemModel.hudToast = HudToast(systemImage: systemImage, title: message)
                        },
                        isFollowing: itemModel.isInWatchlist,
                        // A title kino.pub does not have has no «Подписки» to follow it in.
                        onToggleFollow: itemModel.itemLoaded && !itemModel.isExternal
                          ? { itemModel.toggleWatchlist() } : nil,
                        onFindElsewhere: findElsewhereAction,
                        findElsewhereWaits: findElsewhereWaits,
                        isCatalogOnly: itemModel.isExternal,
                        onHide: { episode, season in
                          itemModel.hide(episode: episode, season: season)
                        },
                        onToggleWatched: { episode, season in
                          itemModel.toggleWatched(episode: episode, season: season)
                        },
                        seasonSchedules: itemModel.seasonSchedules,
                        officialEpisodes: itemModel.officialEpisodes,
                        externalMetadata: itemModel.externalMetadata,
                        seriesBackdropURL: MediaItemHeroView.backdropCandidates(
                          for: itemModel.mediaItem,
                          preferredBackdropURL: itemModel.heroBackdropURL
                        ).first,
                        titleLogoURL: itemModel.heroLogoURL,
                        seasonPosterURL: { [images = appContext.metadataService.images,
                                            item = itemModel.mediaItem] season, pixels in
                          images.url(.poster, kinopubID: item.id, imdb: item.imdb,
                                     width: pixels, season: season)
                        },
                        episodeStillURL: { [images = appContext.metadataService.images,
                                            item = itemModel.mediaItem] season, episode, pixels, thumb, tmdbStill in
                          images.episodeStill(kinopubID: item.id, imdb: item.imdb,
                                              season: season, episode: episode,
                                              pixelWidth: pixels, kinopubThumb: thumb, tmdbStill: tmdbStill)
                        },
                        // Kinopub's own season actions: nothing to mark or download on a page
                        // built from TMDB.
                        onToggleSeasonWatched: itemModel.isExternal ? nil : { season in
                          itemModel.toggleWatched(season: season)
                        },
                        onDownloadSeason: itemModel.isExternal ? nil : { season in
                          itemModel.downloadSeason(season)
                        },
                        onDownloadEpisode: itemModel.isExternal ? nil : { episode, season in
                          itemModel.downloadEpisode(episode, in: season)
                        },
                        seasonPosters: { [itemModel] number in
                          await itemModel.seasonPosters(number)
                        },
                        myShowsEpisode: { [itemModel] season, episode in
                          await itemModel.myShowsEpisode(season: season, episode: episode)
                        },
                        soap4meEpisode: { [itemModel] season, episode in
                          await itemModel.soap4meEpisode(season: season, episode: episode)
                        },
                        soap4mePlay: itemModel.canPlayFromSoap4me ? { [itemModel] season, episode, eid in
                          await itemModel.soap4mePlay(season: season, episode: episode, eid: eid)
                        } : nil,
                        soap4meFiles: itemModel.soap4meFiles,
                        filmixPlay: itemModel.filmixPost?.episodes.isEmpty == false ? { [itemModel] season, episode, voice in
                          await itemModel.filmixPlay(season: season, episode: episode, translation: voice).pair
                        } : nil,
                        filmixFiles: { [itemModel] season, episode in
                          itemModel.filmixFiles(season: season, episode: episode)
                        },
                        lampacBalancers: itemModel.lampacSeriesBalancers,
                        lampacPlay: { [itemModel] season, episode, balancer in
                          await itemModel.lampacPlay(balancer: balancer, season: season, episode: episode)
                        },
                        episodeStills: { [itemModel] season, episode in
                          await itemModel.episodeStills(season: season, episode: episode)
                        },
                        episodeSiteRatings: { [itemModel] season, episode in
                          await itemModel.episodeSiteRatings(season: season, episode: episode)
                        },
                        seasonDetails: { [itemModel] number in
                          await itemModel.seasonDetails(number)
                        },
                        seriesInfo: SeriesInfoPopupContent.Model(
                          title: itemModel.mediaItem.displayTitle,
                          originalTitle: itemModel.mediaItem.originalTitle != itemModel.mediaItem.displayTitle
                            ? itemModel.mediaItem.originalTitle : nil,
                          summary: MediaItemSynopsisSummary(mediaItem: itemModel.mediaItem,
                                                            metadata: itemModel.externalMetadata)),
                        imdbID: itemModel.mediaItem.imdb,
                        onSeasonVisible: { seasonNumber in
                          Task { await itemModel.ensureSeasonSchedule(seasonNumber) }
                        },
                        onOfficialSeasonVisible: { seasonNumber in
                          Task { await itemModel.ensureOfficialSeasonSchedule(seasonNumber) }
                        },
                        onPageOffset: { pageScrollMinY = -$0 })
#if !os(tvOS)
        .modifier(WhereToWatchPopup(request: $episodeWhereToWatchRequest,
                                    title: itemModel.mediaItem.displayTitle,
                                    offers: itemModel.watchOffers, offersCountry: itemModel.watchCountry,
                                    country: itemModel.requestedWatchCountry,
                                    loading: itemModel.watchOffersLoading,
                                    kinoPubCatalogID: itemModel.kinoPubCatalogID,
                                    kinoPubConnected: authState.userState == .authorized,
                                    openKinoPub: openKinoPub,
                                    willOpen: { [itemModel] ip in itemModel.openWhereToWatch(ipCountry: ip) },
                                    selectCountry: { [itemModel] code in itemModel.selectWatchCountry(code) }))
#endif
      }
#if !os(tvOS)
      if seasonsForDisplay?.isEmpty ?? true, !itemModel.itemLoaded, !itemModel.loadFailed,
         itemModel.mediaItem.isEpisodic {
        SeasonsRailView.Placeholder()
      }
#endif

      // Versions of one film sit under the episodes (Sasha, 2026-11-04: seasons/episodes,
      // versions, trailers and videos, ratings), so for a film they are the first row under
      // the hero — "what can I play right now" is the cheapest thing to reach on a remote.
      // Empty for everything with one video, which is almost every film.
      if !itemModel.mediaItem.playbackVariants.isEmpty {
#if os(tvOS)
        versionsRail
          // A UIKit rail is no SwiftUI focus target cell by cell, but the rail as a whole
          // can be one: focusing it hands focus to UIKit, which lands on `entryVariantID`
          // (the shape `TVSidebarSandbox` settled). A `UIFocusSystem` request from here is
          // refused — "ineligible environment" — while a hero control holds focus.
          .focused($focus, equals: .versionsRail)
#else
        versionsRail
          .modifier(VersionsScrollAnchor(phase: itemModel.heroPhase, id: Self.versionsAnchor))
#endif
      }

      // Trailers, teasers and the rest: kino.pub's trailer, then TMDB's videos on YouTube.
      if !trailerEntriesEmpty {
        TrailersRailView(item: itemModel.mediaItem,
                         videos: titlePageVideos,
                         linkProvider: itemModel.linkProvider,
                         stillURLs: trailerStillURLs,
                         showsChrome: true,
                         totalCount: itemModel.titlePageVideosTotal,
                         pendingVideos: itemModel.titlePageVideosPending,
                         onCardShown: { [weak model = itemModel] index in model?.titlePageVideoShown(index) })
      }

#if os(tvOS)
      if FeatureFlags.tvDetailSections {
        tvDetailSections
      } else {
        infoSections
      }
#else
      infoSections
#endif
    }
  }

  /// Everything under the playable rails as the SwiftUI stack it has always been. On
  /// tvOS it is the fallback behind `FeatureFlags.tvDetailSections`; elsewhere it is the page.
  @ViewBuilder
  private var infoSections: some View {
    // Each block is built in its own body pass (`DetailStackBreak`), not inside the
    // page's body: in a Debug build these builder closures take hundreds of KB of stack
    // each, and nested under scrollDetails/contentSections they overflowed the main
    // thread on a real iPad (EXC_BAD_ACCESS in the runtime, 2026-12-09). The simulator
    // runs with the Mac's larger stack and never showed it.
    DetailStackBreak {
    VStack(alignment: .leading, spacing: MediaItemLayout.sectionSpacing) {
      // ScrollViewReader cannot jump to an id inside an unrealized LazyVStack. Keep
      // both hero destinations eager; defer only the tail below them.
      DetailStackBreak {
      VStack(alignment: .leading, spacing: MediaItemLayout.sectionSpacing) {
#if !os(tvOS)
      // A concert's songs, first under its videos, as on tvOS (`MediaItemTVSections.make`).
      let setlist = SetlistTrack.tracks(of: itemModel.mediaItem, music: itemModel.concertMusic)
      MediaItemSetlistSection(
        tracks: setlist,
        // A cover slot while the covers are asked for, and for good once any song has one.
        showsArtwork: (!itemModel.concertMusicSettled && itemModel.concertMusic == nil
                       && DetailsEnrichmentPreferences.metadataFetchingEnabled)
          || setlist.contains { $0.song?.artwork != nil }
      ) { track in
        track.play(in: itemModel.mediaItem) { navigationState.push(.player($0, token: UUID())) }
      }
      MediaItemPerformersSection(performers: ConcertPerformer.performers(itemModel.concertMusic),
                                 isGroup: itemModel.concertMusic?.artist?.kind == .group,
                                 mediaItemID: itemModel.mediaItem.id,
                                 linkProvider: itemModel.linkProvider)
      MediaItemRecordSection(release: itemModel.concertMusic?.release)
#endif
      // A title not out yet has nothing to rate (Sasha, 2026-11-30).
      if !itemModel.isUnreleased {
        // The shipped ratings row, on every platform. It is the validated one; the
        // block experiment below runs beside it, not instead of it.
#if !os(tvOS)
        // The hero's «323K» lands on this header — the scores', not the reviews' — with
        // room above it, under the bar (Sasha, 2026-12-01). The anchor is a real box laid
        // out above the header and pulled back over the section before it, so it moves
        // nothing; a box in a background was not found where it was drawn.
        VStack(alignment: .leading, spacing: 0) {
          Color.clear
            .frame(height: Self.ratingsAnchorMargin)
            .accessibilityHidden(true)
            .id(Self.ratingsAnchor)
          ratingsSection
        }
        .padding(.top, -Self.ratingsAnchorMargin)
#else
        ratingsSection
#endif
#if !os(tvOS)
        // Experiment: scores and opinions as one block section.
        MediaItemRatingsAndReviewsSection(mediaItem: itemModel.mediaItem,
                                          externalMetadata: itemModel.externalMetadata,
                                          summary: itemModel.externalMetadata.reviewsSummary,
                                          likeCount: itemModel.likeCount,
                                          dislikeCount: itemModel.dislikeCount,
                                          destination: ratingsAndReviewsDestination,
                                          tabDestination: { ratingsAndReviewsDestination(tab: $0) })
#endif
      }
#if !os(tvOS)
      // Where else it streams, rents and sells, in the country Settings names.
      MediaItemWhereToWatchSection(offers: itemModel.watchOffersWithLampac, country: itemModel.watchCountry,
                                   keepsEmpty: itemModel.watchCountryChanged,
                                   countryChanged: { itemModel.storedWatchCountryChanged() },
                                   playsInApp: { itemModel.playsSoap4meInApp($0) || itemModel.lampacOffers[$0.provider.id] != nil },
                                   playInApp: { offer in
                                     if let found = itemModel.lampacOffers[offer.provider.id] {
                                       playLampacOffer(found)
                                     } else {
                                       playSoap4meMovie()
                                     }
                                   },
                                   kinoPub: itemModel.kinoPubWatchEntry,
                                   kinoPubCatalogID: itemModel.kinoPubCatalogID,
                                   filmix: itemModel.filmixFiles().isEmpty ? nil : { playFromFilmix(translation: nil) },
                                   lampac: itemModel.lampacFilmBalancers.isEmpty ? nil : { playFromLampac(nil) })
        .id(Self.whereToWatchAnchor)
#else
      // tvOS fallback SwiftUI stack: thumbs live on the TVUIKit card when that flag is on.
      MediaItemCommunityVoteSection(likeCount: itemModel.likeCount,
                                    dislikeCount: itemModel.dislikeCount,
                                    myVote: itemModel.myVote,
                                    onVote: { _ in itemModel.askToVote() })
        .detailFocusSection()
#endif
      }
      }
      MediaItemVerticalStack(spacing: MediaItemLayout.sectionSpacing) {
        if itemModel.mediaItem.presentation.showsCastPortraits {
          MediaItemCastSection(mediaItem: itemModel.mediaItem,
                               linkProvider: itemModel.linkProvider,
                               cast: itemModel.castSection,
                               destination: castAndCrewDestination)
            .detailFocusSection()
        }
#if !os(tvOS)
        if itemModel.mediaItem.presentation.showsCharacters {
          MediaItemCharactersSection(characters: itemModel.characters,
                                     mediaItemID: itemModel.mediaItem.id,
                                     linkProvider: itemModel.linkProvider)
        }
#endif
        MediaItemAwardsSection(awards: itemModel.awards,
                               destination: itemModel.awards.isEmpty ? nil
                                 : itemModel.linkProvider.awards(TitleAwards(item: itemModel.mediaItem,
                                                                             awards: itemModel.awards)))
          .detailFocusSection()
        // Where to go next comes before the reading matter: the shelves are the page's
        // recommendations, and stills and trivia are the tail you reach only if you are
        // still here. Everything about *this* title (ratings and reviews, vote, cast,
        // awards) stays above them. Reviews used to be in this tail; they moved up into
        // the ratings block on the pointer platforms.
        MediaItemRelatedRowsSection(rows: itemModel.relatedRows,
                                    relatedItem: { itemModel.relatedItem(forCardID: $0) },
                                    linkProvider: itemModel.linkProvider,
                                    cardMenu: relatedRowsMenu,
                                    pendingShelves: itemModel.pendingRelatedShelfTitles)
          .detailFocusSection()
        MediaItemPhotosSection(stills: itemModel.externalMetadata.stills,
                               title: itemModel.mediaItem.displayTitle)
          .detailFocusSection()
#if !os(tvOS)
        MediaItemFactsSection(facts: itemModel.externalMetadata.facts)
        // Both variants are on the page while the block experiment runs: the merged
        // Ratings and Reviews block above, and the standalone Reviews section here,
        // where it shipped. Comparing them needs both visible; one of them goes with
        // this comment.
        MediaItemReviewsSection(mediaItem: itemModel.mediaItem,
                                reviews: itemModel.externalMetadata.reviews,
                                summary: itemModel.externalMetadata.reviewsSummary,
                                destination: ratingsAndReviewsDestination)
        // Same rail shape as Facts/Reviews, for the two things worth a glance before
        // the table below: what this release technically is, and whether it's OK for
        // the room. `InfoFooter` (Uploaded / Last Update / source credit), inside
        // `MediaItemInfoColumns`, is untouched.
        MediaItemBadgeCardsSection(mediaItem: itemModel.mediaItem,
                                  externalMetadata: itemModel.externalMetadata,
                                  skipPreview: itemModel.skipPreview)
#endif
        MediaItemInfoColumns(mediaItem: itemModel.mediaItem,
                             externalMetadata: itemModel.externalMetadata,
                             metadataPath: MetadataPathSwitch(model: itemModel),
                             musicLinks: itemModel.concertMusic?.links ?? [])
          .detailFocusSection()
      }
    }
    }
  }

#if os(tvOS)
  /// Everything under the hero as one collection, in columns — see `MediaItemTVSections`
  /// for what is on it and in what order, and `MediaItemTVPage` for what Select does.
  private var tvDetailSections: some View {
    MediaItemTVPage(model: itemModel, cardMenu: relatedRowsMenu)
  }
#endif

  private var castAndCrewDestination: (any Hashable)? {
#if os(tvOS)
    nil
#else
    let cast = itemModel.castSection
    return itemModel.linkProvider.castAndCrew(CastAndCrew(item: itemModel.mediaItem, cast: cast.members, crew: cast.crew))
#endif
  }

  /// Always present. The block's header and every card in it lead to the same page,
  /// and that has to be true before the reviews arrive as well as after — a chevron
  /// that appears halfway through enrichment is a control the user watched grow.
  private var ratingsAndReviewsDestination: any Hashable {
    ratingsAndReviewsDestination(tab: .all)
  }

  private func ratingsAndReviewsDestination(tab: RatingsTab) -> any Hashable {
    itemModel.linkProvider.ratingsAndReviews(
      RatingsAndReviews(item: itemModel.mediaItem,
                        metadata: itemModel.externalMetadata,
                        likeCount: itemModel.likeCount,
                        dislikeCount: itemModel.dislikeCount,
                        tab: tab)
    )
  }

  /// tvOS: the plain page — it draws nothing behind itself; the stack's backdrop is
  /// what shows through (`tvBackdrop`). iOS / macOS keep the optional blurred-poster
  /// wash behind the whole page.
  @ViewBuilder
  private var pageBackground: some View {
#if os(tvOS)
       Color.clear
#else
    if usesBlurredBackdrop {
      blurredBackdrop
    } else if FeatureFlags.detailAmbientBackdropEnabled,
       itemModel.mediaItem.posters.hasSpecifiedWide {
      ambientBackground
    } else {
      genericBackground
    }
#endif
  }

  /// Settings › Appearance (`TitlePageBackdropPreference`): the page on a blurred,
  /// darkened copy of the hero's picture (the poster when there is none), fixed behind
  /// the scroll.
  private var usesBlurredBackdrop: Bool {
    TitlePageBackdropPreference.isBlurred
  }

#if !os(tvOS)
  private var blurredBackdrop: some View {
    let item = itemModel.mediaItem
    var urls = MediaItemHeroView.backdropCandidates(for: item, preferredBackdropURL: itemModel.heroBackdropURL)
    let poster = item.posters.medium.isEmpty ? nil
      : URL(string: CoverArtwork.resolve(url: item.posters.medium, kinopoiskID: item.kinopoisk))
    if let poster, !urls.contains(poster) {
      urls.append(poster)
    }
    // The colours the card brought, for the picture the page draws first (backdrop, then a
    // cover, then the poster): the mesh paints before any picture is fetched.
    let colors = itemModel.externalMetadata
      .pictureColors(kinds: ["backdrop", "cover", "poster"], languages: ["und", "ru", "en"])
      .flatMap(ArtworkColors.init(rawValue:))
    return MediaItemBlurredBackdrop(urls: urls, placeholder: poster, cardColors: colors)
#if os(macOS)
      .ignoresSafeArea(edges: .top)
#else
      .ignoresSafeArea()
#endif
  }
#endif

  /// What the page sits on with `detailAmbientBackdropEnabled` off: the app background
  /// and nothing else — no still, no blur buffer, nothing decoded for it.
  private var genericBackground: some View {
    Color.Piratic.background
#if os(macOS)
      // Same reason as `ambientBackground`: ignoring horizontally paints under the
      // sidebar and makes every rail look clipped.
      .ignoresSafeArea(edges: .top)
#else
      .ignoresSafeArea()
#endif
  }

  private var ambientBackground: some View {
    ZStack {
      Color.Piratic.background
/// TODO IT MUST BE SAME IDENTICAL PICTURE - WIDE ONE. TVOS, IOS, MACOS, etc
      MediaItemPosterWash(url: URL(string: verticalCover(itemModel.mediaItem.posters.medium)))
        .opacity(0.55)

      Color.Piratic.background.opacity(0.55)
    }
    .clipped()
#if os(macOS)
    // Horizontal ignore paints the wash under the sidebar and makes every rail
    // look clipped; keep the bleed on tvOS/iOS only.
    .ignoresSafeArea(edges: .top)
#else
    .ignoresSafeArea()
#endif
  }

#if os(tvOS)
  /// This title's picture for the stack's backdrop. The id is the title, so a payload
  /// that only adds a palette later animates in place rather than crossfading.
  /// Published even with no candidates: an unpublished key keeps the previous page's
  /// picture up, and an empty backdrop is what says "system background".
  private var tvBackdrop: PageBackdrop? {
    _ = coverLanguage
    let urls = MediaItemHeroView.backdropCandidates(
      for: itemModel.mediaItem,
      preferredBackdropURL: itemModel.heroBackdropURL
    )
    return PageBackdrop(id: Route.backdropKey(itemID: itemModel.mediaItemId),
                        imageURLs: urls,
                        placeholderURLs: backdropPlaceholders,
                        meshColors: tvColorBackdrop ? tvPosterColors : nil)
  }

  /// The poster's colours for the «Цвета картинки» backdrop: known from an earlier
  /// download of the poster, else the card's (`TitleMetadata.pictureColors`), else asked
  /// of the worker once (`loadTVPosterColors`).
  private var tvPosterColors: ArtworkColors? {
    tvFetchedPosterColors
      ?? backdropPlaceholders.lazy.compactMap(Artwork.colors(for:)).first
      ?? itemModel.externalMetadata.pictureColors(kinds: ["poster"], languages: ["und", "ru", "en"])
        .flatMap(ArtworkColors.init(rawValue:))
  }

  private func loadTVPosterColors() async {
    guard tvColorBackdrop, tvPosterColors == nil else { return }
    for url in backdropPlaceholders {
      if let colors = await Artwork.fetchColors(for: url) {
        guard !Task.isCancelled else { return }
        tvFetchedPosterColors = colors
        return
      }
    }
  }

  /// The art the card that opened this page drew — its cover in the viewer's cover
  /// language, either size, then kino.pub's own — blurred under the hero until the
  /// backdrop is in. Nothing to fetch in the usual case: the card decoded it already.
  private var backdropPlaceholders: [URL] {
    let posters = itemModel.mediaItem.posters
    guard itemModel.hasPaintedItem else { return [] }
    var seen = Set<String>()
    return [verticalCover(posters.medium), verticalCover(posters.big), posters.medium, posters.big]
      .filter { !$0.isEmpty && seen.insert($0).inserted }
      .compactMap(URL.init(string:))
  }
#endif

  /// A vertical cover (`medium` / `big` / `small`) in the viewer's cover language.
  /// Wide art is left alone: this only runs when the caller already chose a poster size.
  /// kino.pub's trailer card: the hero's own backdrop first (the same URL, so a cache
  /// hit), then kino.pub's `wide` or its guess from the poster path.
  private var trailerStillURLs: [URL] {
    let item = itemModel.mediaItem
    var urls = MediaItemHeroView.backdropCandidates(for: item, preferredBackdropURL: itemModel.heroBackdropURL)
    if let wide = item.posters.wideURL,
       let url = URL(string: CoverArtwork.resolve(url: wide, kinopoiskID: item.kinopoisk)),
       !urls.contains(url) {
      urls.append(url)
    }
    return urls
  }

  private func verticalCover(_ url: String) -> String {
    _ = coverLanguage
    return CoverArtwork.resolve(url: url, kinopoiskID: itemModel.mediaItem.kinopoisk)
  }


  /// soap4.me's film in our player («Где смотреть»'s soap4.me card), or a toast when it gives
  /// nothing.
  private func playSoap4meMovie() {
    Task { @MainActor in
      guard let video = await itemModel.soap4mePlayMovie() else {
        errorHandler.setMessage(String(localized: "MediaItem_Soap4mePlayFailed"))
        return
      }
#if os(macOS)
      PlaybackWindowState.shared.show(item: video, mode: .trailer, from: navigationState)
      openWindowForSoap4me(id: PlaybackWindowState.windowID)
#else
      navigationState.push(.trailerPlayer(video, token: UUID()))
#endif
    }
  }

  /// A film from the viewer's Lampac server in our player (trailer mode), or a toast.
  private func playFromLampac(_ balancer: LampacBalancer?) {
    Task { @MainActor in
      guard let video = await itemModel.lampacPlay(balancer: balancer) else {
        errorHandler.setMessage(String(localized: "MediaItem_LampacPlayFailed"))
        return
      }
#if os(macOS)
      PlaybackWindowState.shared.show(item: video, mode: .trailer, from: navigationState)
      openWindowForSoap4me(id: PlaybackWindowState.windowID)
#else
      navigationState.push(.trailerPlayer(video, token: UUID()))
#endif
    }
  }

  /// The video a «Где смотреть» card found through Lampac (Rutube, VK Видео), or a toast.
  private func playLampacOffer(_ offer: LampacOffer) {
    Task { @MainActor in
      guard let video = await itemModel.lampacPlay(offer: offer) else {
        errorHandler.setMessage(String(localized: "MediaItem_LampacPlayFailed"))
        return
      }
#if os(macOS)
      PlaybackWindowState.shared.show(item: video, mode: .trailer, from: navigationState)
      openWindowForSoap4me(id: PlaybackWindowState.windowID)
#else
      navigationState.push(.trailerPlayer(video, token: UUID()))
#endif
    }
  }

  /// A film from Filmix in our player (trailer mode), or a toast when Filmix gives nothing.
  private func playFromFilmix(translation: String?) {
    Task { @MainActor in
      let outcome = await itemModel.filmixPlay(translation: translation)
      guard let video = outcome.video else {
        errorHandler.setMessage(outcome.failure ?? String(localized: "MediaItem_FilmixPlayFailed"))
        return
      }
#if os(macOS)
      PlaybackWindowState.shared.show(item: video, mode: .trailer, from: navigationState)
      openWindowForSoap4me(id: PlaybackWindowState.windowID)
#else
      navigationState.push(.trailerPlayer(video, token: UUID()))
#endif
    }
  }

  private static func openWatchlist(_ navigationState: NavigationState) {
#if os(macOS)
    navigationState.selectedTab = .watchlist
#else
    navigationState.selectedTab = SectionVisibilityStore.shared.isTabVisible(.watchlist) ? .watchlist : .library
#endif
  }
}

extension View {
  /// One focus section per detail-page content section, so Up/Down travels
  /// section-to-section instead of creeping element-by-element, and a section holds
  /// focus internally while you move across it. The hero is the same shape one level up.
  ///
  /// Only applied to sections that do not already declare their own: the ratings row
  /// and `SeasonsRailView` build theirs internally, and nesting would fight them.
  @ViewBuilder
  func detailFocusSection() -> some View {
#if os(tvOS)
    focusSection()
#else
    self
#endif
  }
}

/// The vote chooser. tvOS's system dialog drops the image on a button, so the thumbs
/// are drawn here. Everywhere else the system dialog keeps them.
private struct VoteChoicePresentation: ViewModifier {
  @Binding var isPresented: Bool
  var onVote: (Bool) -> Void

  func body(content: Content) -> some View {
#if os(tvOS)
    content.fullScreenCover(isPresented: $isPresented) {
      VoteChoiceDialog(onUp: { choose(true) },
                       onDown: { choose(false) },
                       onCancel: { isPresented = false })
        .presentationBackground(.clear)
    }
#else
    content.confirmationDialog("MediaItem_VoteChoice".localized,
                               isPresented: $isPresented,
                               titleVisibility: .visible) {
      Button("Like".localized, systemImage: "hand.thumbsup") { onVote(true) }
      Button("Dislike".localized, systemImage: "hand.thumbsdown") { onVote(false) }
      Button("Cancel".localized, role: .cancel) {}
    } message: {
      Text("MediaItem_VoteLocked".localized)
    }
#endif
  }

  private func choose(_ up: Bool) {
    isPresented = false
    onVote(up)
  }
}

#if os(tvOS)
private struct VoteChoiceDialog: View {
  var onUp: () -> Void
  var onDown: () -> Void
  var onCancel: () -> Void

  var body: some View {
    ZStack {
      Color.black.opacity(0.55).ignoresSafeArea()
      VStack(spacing: 28) {
        Text("MediaItem_VoteChoice")
          .font(.title2.weight(.semibold))
        Text("MediaItem_VoteLocked")
          .font(.body)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 560)
        VStack(spacing: 16) {
          choice("Like", systemImage: "hand.thumbsup", action: onUp)
          choice("Dislike", systemImage: "hand.thumbsdown", action: onDown)
          Button("Cancel".localized, role: .cancel, action: onCancel)
            .buttonStyle(.bordered)
        }
        .frame(width: 520)
      }
      .padding(48)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
    }
    .onExitCommand(perform: onCancel)
  }

  private func choice(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label(title.localized, systemImage: systemImage)
        .frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered)
  }
}
#endif

struct MediaItemView_Previews: PreviewProvider {
  struct Preview: View {
    var body: some View {
      MediaItemView(model: MediaItemModel(mediaItemId: MediaItem.mock().id,
                                          itemsService: VideoContentServiceMock(),
                                          downloadManager: DownloadManager<DownloadMeta>(fileSaver: FileSaver(),
                                                                                      database: DownloadedFilesDatabase<DownloadMeta>(fileSaver: FileSaver())),
                                          linkProvider: AppRoutesLinkProvider(),
                                          errorHandler: ErrorHandler()))
    }
  }
  static var previews: some View {
    NavigationStack {
      Preview()
    }
  }
}

/// The title's vertical poster as a wash of its colours: decoded into a tiny buffer,
/// blurred opaque there and scaled up, so the blur costs a 160×90 pass, not a
/// screen-sized one. Behind the page (`ambientBackground`) and under the hero's picture
/// until it arrives — or when it never does (`MediaItemHeroView.scrollingBackdrop`).
///
/// No `drawingGroup()`: compositing the blur into a Metal offscreen buffer asked for
/// RGBA on iPhone Duo and crashed with `CVPixelBufferCreate … -6680` when opening a
/// title from the Home banner (Sasha, 2026-11-26). GPU scales the small blurred still.
struct MediaItemPosterWash: View {
  let url: URL?
  /// Whether the poster drew: the hero dims it and darkens its chrome only once it has —
  /// a dim over a poster still loading, or one that failed, was a flat grey band with
  /// white text on the light page (2026-11-09).
  var onOutcome: ((Bool) -> Void)? = nil
  /// Settings › «Фон детальной страницы» › «Цвета картинки»: the poster's colours as a mesh
  /// over its blur, not the poster itself (Sasha, 2026-12-04: «цвета постера а не постер
  /// сам»). The blur stays under it until the colours are known.
  @AppStorage(ArtworkColorBackdropPreference.storageKey)
  private var colorBackdrop = ArtworkColorBackdropPreference.isOn

  var body: some View {
    blurredPoster
      .overlay {
        if colorBackdrop, let url {
          ArtworkColorBackdrop(urls: [url]) { Color.clear }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
  }

  private var blurredPoster: some View {
    Color.clear
      .overlay {
        // Paints from the memory cache on the first frame, as `CachedRemoteImage` did.
        FallbackRemoteImage(urls: url.map { [$0] } ?? [], contentMode: .fill,
                            size: Self.buffer,
                            onLoaded: { onOutcome?(true) },
                            onFailed: { onOutcome?(false) })
          .frame(width: Self.buffer.width, height: Self.buffer.height)
          .clipped()
          .blur(radius: Self.blur, opaque: true)
          // The poster's own colours: boosted 1.6×, a red and yellow poster stood in for
          // the picture as an acid smear on opening (Sasha, 2026-12-09, «Бунт»).
          .scaleEffect(Self.scale)
      }
      .clipped()
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private static let buffer = CGSize(width: 160, height: 90)
  private static let blur: CGFloat = 10
  private static let scale: CGFloat = 14
}

#if !os(tvOS)
/// The title page's blurred backdrop (`TitlePageBackdropPreference`): the first of `urls`
/// that loads, decoded into a 160×90 buffer, blurred opaque there and scaled up to fill
/// the page — the blur costs a tiny pass once, not a live material over the scroll
/// (`MediaItemPosterWash`'s recipe, sized to whatever it fills instead of a fixed scale).
/// Darkened under the page's dark text colours; more so with Increase Contrast.
struct MediaItemBlurredBackdrop: View {
  let urls: [URL]
  /// Painted under the picture while it loads: the poster the card just showed, from the
  /// image cache. A title opened from a card waited ~1.5 s on black for the backdrop
  /// (guest Home, 2026-12-03 trace); the picture covers it when it lands.
  var placeholder: URL? = nil
  /// The picture's colours from the title's card (`TitleMetadata.pictureColors`), for the
  /// colour background before the picture itself has said them.
  var cardColors: ArtworkColors? = nil
  @Environment(\.colorSchemeContrast) private var contrast
  /// Settings › Appearance: the picture's colour mesh instead of the blur
  /// (`ArtworkColorBackdropPreference`); the blur stays until the colours are known.
  @AppStorage(ArtworkColorBackdropPreference.storageKey)
  private var colorBackdrop = ArtworkColorBackdropPreference.isOn

  var body: some View {
    if colorBackdrop {
      ArtworkColorBackdrop(urls: placeholder.map { urls + [$0] } ?? urls, seed: cardColors) { blurred }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    } else {
      blurred
    }
  }

  private var blurred: some View {
    GeometryReader { proxy in
      let size = proxy.size
      let scale = max(size.width / Self.buffer.width, size.height / Self.buffer.height)
      ZStack {
        Color.black
        ZStack {
          if let placeholder, urls.first != placeholder {
            FallbackRemoteImage(urls: [placeholder], contentMode: .fill, size: Self.buffer,
                                paintsFromMemory: true)
          }
          // Over the poster, a fetched picture fades in rather than cutting (the colour
          // jump was visible on the 2026-12-03 recording).
          FallbackRemoteImage(urls: urls, contentMode: .fill, size: Self.buffer,
                              paintsFromMemory: true, fadesInFetched: placeholder != nil)
        }
          .frame(width: Self.buffer.width, height: Self.buffer.height)
          .clipped()
          .blur(radius: Self.blur, opaque: true)
          .saturation(1.3)
          .scaleEffect(max(scale, 1))
          .frame(width: size.width, height: size.height)
        Color.black.opacity(contrast == .increased ? Self.dimIncreasedContrast : Self.dim)
      }
      .frame(width: size.width, height: size.height)
    }
    .clipped()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private static let buffer = CGSize(width: 160, height: 90)
  private static let blur: CGFloat = 6
  private static let dim: Double = 0.45
  private static let dimIncreasedContrast: Double = 0.7
}

/// `.dark` for what it wraps when on; nothing at all when off.
struct ForcedDarkScheme: ViewModifier {
  let isOn: Bool

  func body(content: Content) -> some View {
    if isOn {
      content.environment(\.colorScheme, .dark)
    } else {
      content
    }
  }
}
#endif

#if os(iOS) || os(visionOS)
/// UIKit's view-controller appearance calls for a SwiftUI page: `viewWillDisappear`
/// arrives as an interactive pop starts, `viewWillAppear` again if it is cancelled.
/// A hidden child controller, so the page's hosting controller forwards them to it.
struct AppearanceTransitionProbe: UIViewControllerRepresentable {
  var onWillAppear: () -> Void
  var onWillDisappear: () -> Void

  func makeUIViewController(context: Context) -> Controller { Controller() }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.onWillAppear = onWillAppear
    controller.onWillDisappear = onWillDisappear
  }

  final class Controller: UIViewController {
    var onWillAppear: (() -> Void)?
    var onWillDisappear: (() -> Void)?

    override func loadView() {
      view = UIView()
      view.isHidden = true
      view.isUserInteractionEnabled = false
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      onWillAppear?()
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      onWillDisappear?()
    }
  }
}
#endif

#if os(macOS)
extension MediaItemView {
  /// The original name under the toolbar title when it is not the same words.
  fileprivate var macToolbarSubtitle: String {
    let item = itemModel.mediaItem
    return item.originalTitle != item.displayTitle ? item.originalTitle : ""
  }
}

/// A toolbar Menu's label on the title page (both «…»: Кинопаб's and a title it lacks). A Menu's glyph does not follow the glass
/// under it as a plain button's (or a Menu grouped with one) does: «…» stayed black on the
/// dark glass over the dark page's rows beside the gear's white (Sasha, 2026-12-05). Dark
/// on the label only then; on the whole Menu it went faint grey, always dark drew white on
/// the light glass at the top. Reads the phase itself, so the page does not re-run.
private struct LoneMenuLabel<Content: View>: View {
  let phase: MediaItemHeroPhase
  let overDarkPage: Bool
  @ViewBuilder let content: Content
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    content
      .environment(\.colorScheme, overDarkPage && phase.isHeroPastToolbar ? .dark : colorScheme)
  }
}

/// The title page's toolbar: dark over the picture, nameless while the hero is on screen,
/// the system's own once the hero has gone under it. Reads the phase itself, so only
/// this modifier — not the page — re-runs when the hero crosses.
private struct MacTitlePageToolbar: ViewModifier {
  let phase: MediaItemHeroPhase
  let itemID: Int
  let title: String
  let subtitle: String
  /// The page is dark over its blurred picture or colours (`TitlePageBackdropPreference`).
  var forcesDark = false
  @Environment(NavigationState.self) private var navigationState

  func body(content: Content) -> some View {
    let past = phase.isHeroPastToolbar
    content
      // No scheme of our own over the picture: the toolbar's glass picks light or dark
      // glyphs from what is under it, as Finder's and Yattee's do. A forced dark scheme
      // drew white glyphs on light glass over a light picture, unreadable (Sasha,
      // 2026-11-29), and its flip rebuilt the toolbar's items (~25 ms).
      .navigationTitle(past ? title : "")
      .preference(key: MacWindowMenuTitleKey.self, value: title)
      .navigationSubtitle(past ? subtitle : "")
      // The system's soft edge under the toolbar arrives with the title and leaves with
      // it: over the picture the toolbar floats bare.
      .scrollEdgeEffectStyle(.soft, for: .top)
      .scrollEdgeEffectHidden(!past, for: .top)
      // A hidden toolbar background took the scroll edge with it: hidden over the
      // picture only, the system's own once the rows are under the toolbar.
      .toolbarBackgroundVisibility(past ? .automatic : .hidden, for: .windowToolbar)
      // The window's Back / Forward draw for the dark glass once the dark page's rows are
      // under the toolbar (`MacToolbarOverDarkPageKey`); this page's own «…» does already.
      .preference(key: MacToolbarOverDarkPageKey.self, value: forcesDark && past)
      // The name for the window's Back / Forward menus.
      .onChange(of: title, initial: true) {
        navigationState.macHistory.remember(title: title, for: itemID)
      }
  }
}
#endif

#if os(iOS) || os(visionOS)
/// The title page's navigation bar on iPhone and iPad. Over the hero: no title (the hero
/// spells it out; a blank key drew a lone «.» there), a clear bar and no scroll-edge
/// effect, so the picture runs to the top edge unbroken as the Home banner's does — the
/// soft edge had drawn a blurred strip across the picture (Sasha, 2026-11-10). Light
/// controls while a picture is under them. Once the hero has gone under the bar, the
/// system's bar, its edge effect and the title. Reads the phase itself, so only this
/// modifier re-runs when the hero crosses.
private struct PhoneTitlePageBar: ViewModifier {
  let phase: MediaItemHeroPhase
  let title: String
  /// The page is dark over its blurred picture (`TitlePageBackdropPreference`): so is the bar.
  var forcesDark = false
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    let past = phase.isHeroPastToolbar
    content
      // The page's name is always the title, so the Back button's long-press history lists
      // it (Sasha, 2026-11-30: empty rows there); the bar draws it only once the hero is
      // under it, as the principal item, which stands in for the title in the bar alone.
      .navigationTitle(Text(verbatim: title))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          Text(verbatim: title)
            .font(.headline)
            .lineLimit(1)
            .opacity(past ? 1 : 0)
            .accessibilityHidden(!past)
        }
      }
      // No bar backing of our own: past the hero the system's soft scroll edge is all
      // there is under the bar's glass, as on Home. A `.bar` backing here (and Home's)
      // was a grey band across the top that slid with the page on a swipe back
      // (Sasha, 2026-12-01).
      .toolbarColorScheme(forcesDark || (!past && phase.showsPicture) ? .dark : colorScheme, for: .navigationBar)
      // The tab bar too: light glass with dark labels under a dark page read as a hole
      // in it. Only while the page asks for it; otherwise the bar is left alone.
      .toolbarColorScheme(forcesDark ? .dark : nil, for: .tabBar)
      // Soft, said outright: left to `.automatic` the page got the hard edge, an opaque
      // band with a hairline under the bar (2026-12-01, iOS 27.3 simulator).
#if !os(visionOS)
      // visionOS has no scroll edge effect.
      .scrollEdgeEffectStyle(.soft, for: .top)
      .scrollEdgeEffectHidden(!past, for: .top)
#endif
  }
}
#endif

/// The title page mounts only the sections near the viewport on iOS/macOS. An eager stack
/// built every cast member, shelf and footer before the hero could settle. tvOS keeps its
/// established eager wrapper around the separate TVUIKit collection and its focus graph.
/// The content closure runs in this view's own body, not in its parent's (see `DetailStackBreak`).
private struct MediaItemVerticalStack<Content: View>: View {
  let spacing: CGFloat
  let content: () -> Content

  init(spacing: CGFloat, @ViewBuilder content: @escaping () -> Content) {
    self.spacing = spacing
    self.content = content
  }

  @ViewBuilder
  var body: some View {
#if os(tvOS)
    VStack(alignment: .leading, spacing: spacing) { content() }
#else
    LazyVStack(alignment: .leading, spacing: spacing) { content() }
#endif
  }
}

/// Builds its content in its own body pass instead of inside the parent's body, so a large
/// `@ViewBuilder` closure starts on a fresh stack from the attribute graph rather than on
/// top of the whole page's builder frames. Layout and identity are unchanged: it draws
/// exactly its content.
private struct DetailStackBreak<Content: View>: View {
  let content: () -> Content

  init(@ViewBuilder content: @escaping () -> Content) {
    self.content = content
  }

  var body: some View { content() }
}

#if os(iOS) || os(visionOS)
/// The bar's Download glyph: an arrow, a spinner while the links are fetched, the App
/// Store ring with a small pause (an arrow when paused) while it runs, and the filled
/// disc the cards show once it is on the device. Observes `DownloadsCenter` itself, as
/// `HeroDownloadLabel` does: the library store does not republish mp4 progress ticks.
private struct ToolbarDownloadLabel: View {
  let phase: MediaActionDownloadPhase
  let mediaItem: MediaItem
  @ObservedObject private var center = AppContext.shared.downloadsCenter

  var body: some View {
    Label {
      Text(title)
    } icon: {
      icon
    }
    .accessibilityLabel(Text(title))
  }

  @ViewBuilder
  private var icon: some View {
    switch phase {
    case .idle:
      Image(systemName: "arrow.down.to.line")
    case .preparing:
      // The circle the ring will fill holds the place, so the group keeps its width.
      Image(systemName: "circle")
        .hidden()
        .overlay { ProgressView().controlSize(.small) }
    case .downloading(let progress):
      let live = activity
      Image(systemName: "circle")
        .hidden()
        .overlay {
          CircularProgressRing(progress: live?.progress ?? progress,
                               lineWidth: MediaActionMetrics.downloadRingWidth)
            .animation(.linear(duration: 0.25), value: live?.progress ?? progress)
        }
        .overlay {
          Image(systemName: live?.isActive == false ? "arrow.down" : "pause.fill")
            .scaleEffect(0.5)
            .contentTransition(.symbolEffect(.replace))
        }
    case .downloaded:
      Image(systemName: "arrow.down.circle.fill")
    }
  }

  private var title: String {
    switch phase {
    case .idle, .preparing: String(localized: "Download")
    case .downloading: activity?.isActive == false ? String(localized: "Resume Download")
                                                   : String(localized: "Pause Download")
    case .downloaded: String(localized: "Delete Download")
    }
  }

  private var activity: DownloadActivity? {
    guard case .downloading = phase else { return nil }
    let video: Int?
    let season: Int?
    if let (s, e) = mediaItem.primaryEpisode {
      video = e.number
      season = s.number
    } else {
      video = mediaItem.primaryVideo?.number
      season = nil
    }
    return center.activities.first {
      $0.meta.id == mediaItem.id && $0.meta.metadata.video == video && $0.meta.metadata.season == season
    }
  }
}
#endif

#if !os(tvOS)
/// Where «+ ещё N» scrolls the page: a box above the versions rail, so the hero ends
/// exactly under the toolbar. The bar takes over (title, background) once the hero's
/// bottom is under it (`barTakesOver`), and the rail's heading sits right below the bar
/// (Sasha's Mac, 2026-12-09: a fixed margin left the hero's buttons bare under a nameless
/// bar). In the stack, not a background: `scrollTo` did not find a box drawn in a
/// background (`ratingsAnchor`). Reads the phase itself, so the page does not re-run.
private struct VersionsScrollAnchor: ViewModifier {
  let phase: MediaItemHeroPhase
  let id: String

  func body(content: Content) -> some View {
    // The rail is the page's first row under the hero, one page gap below it. A point
    // less, so the hero's bottom lands just past the bar's edge, not on it.
    let height = max(phase.topChromeInset + MediaItemLayout.pageSpacing - 1, 1)
    VStack(alignment: .leading, spacing: 0) {
      Color.clear
        .frame(height: height)
        .accessibilityHidden(true)
        .id(id)
      content
    }
    .padding(.top, -height)
  }
}
#endif
