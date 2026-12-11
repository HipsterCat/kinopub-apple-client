import Foundation
import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticKit
import PiraticMedia
import PiraticMetadata
import PiraticLogging

/// Primary chrome — classic system `TabView` tab bar on every platform.
///
/// The browse destinations live in **one table** (`browseTabs`); each platform only
/// decides how a tab *labels* itself and which utility ends surround them. Before that
/// they were four hand-written trees that had to be edited in parallel every time a tab
/// changed, which is how the iPad bar's comment ended up describing a shape its own code
/// did not build.
///
/// - **tvOS:** `.tabBarOnly` (top); glyph · words (Home … TV, Library) · glyph. Search is
///   the **first** tab (left of Home) — not `role: .search`, which pins trailing.
/// - **macOS:** `.tabBarOnly`; no Settings tab (Settings window / ⌘,); no Search tab —
///   compact trailing toolbar search via `macToolbarSearch()` on each `RouteStack`
///   (Finder/Photos). Return opens Search results.
/// - **iPad:** `.sidebarAdaptable`; no Settings tab — the Home banner's and Library's gear
///   open the Settings sheet, as on iPhone (Sasha, 2026-11-16).
/// - **iPhone:** bottom bar; `Tab(role: .search)` pins Search trailing (HIG).
///
/// Badges are `@available(tvOS, unavailable)` on `TabContent` — verified in the 27.0 SDK
/// interface, not assumed — so only the non-TV bars carry the Library count.
///
/// PARKED (do not re-enable until locked properly per docs/WWDC): `.sidebarAdaptable`,
/// `TabViewCustomization`, custom `NavigationSplitView` sidebars, Home segmented
/// Movies/Series. Prototypes remain in `Views/UILab/`.
struct TabsNavigationView: View {

  @Environment(\.appContext) var appContext
#if os(iOS) || os(visionOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
  @Environment(NavigationState.self) var navigationState
#if DEBUG
  @MainActor private static var switchPlanStarted = false
#endif
  @Environment(ErrorHandler.self) var errorHandler
  @EnvironmentObject var authState: AuthState

  /// A source is connected (kino.pub, today the only one): its places are in the menus.
  private var hasSource: Bool { authState.userState == .authorized }

  /// Whether a place belongs in the menus now: kino.pub's own only while it is connected.
  private func isAvailable(_ place: SidebarPlace) -> Bool {
    hasSource || place.worksWithoutSource
  }

  /// Ticked in the sidebar's Edit; without a source the places TMDB fills start ticked.
  private func isShown(_ place: SidebarPlace) -> Bool {
    sectionStore.isSidebarPlaceVisible(place, withoutSource: !hasSource)
  }

  @EnvironmentObject var networkMonitor: NetworkMonitor
  @ObservedObject private var sectionStore = SectionVisibilityStore.shared
  /// Signed in, TMDB pages' bookmarks still live on the device: their row shows once there
  /// is one (`.bookmark(LocalBookmarkStore.folderID)`, beside kino.pub's folders).
  /// Only whether there is one: the shell is not redrawn for every change to the list.
  @State private var hasLocalBookmarks = LocalBookmarkStore.shared.hasBookmarks
  private var showsLocalBookmarksRow: Bool { hasSource && hasLocalBookmarks }
  @ObservedObject private var downloadsBadge = AppContext.shared.downloadsCenter.badge

  @State private var sidebarFolders: [Bookmark] = []
  /// Each section's model, made once and kept for the whole run: a section rebuilt on
  /// coming back to it finds its rows, its banner and its search where they were, rather
  /// than fetching again into a new model (Sasha, 2026-10-31).
  @State private var sectionModels = SectionModels()
#if os(macOS)
  @FocusState private var detailFocused: Bool
  @State private var heroStep: HeroStepRequest?
  @State private var pageScroll: PageScrollRequest?
  @Environment(\.openWindow) private var openWindow
  @Environment(\.windowUnderModalSheet) private var windowUnderModalSheet
#endif
  @State private var sidebarSyncedAt: Date?
  /// Bumped at every sign-out: a list asked for before it is the old account's, even if
  /// another account has signed in by the time it answers.
  @State private var sessionEpoch = 0
  @Environment(\.scenePhase) private var scenePhase
  private static let sidebarSyncTTL: TimeInterval = 120

  /// The sidebar item (Mac) / tab (iPad) the app was on, restored at launch. App storage,
  /// not scene storage: a Mac quit with «Close windows when quitting» on (the default)
  /// restores no scene, and the place was lost every time.
  ///
  /// Plain `UserDefaults`, not `@AppStorage`: the shell only reads it once, at launch, and
  /// `@AppStorage` made every section switch evaluate this whole view a second time in
  /// the same frame — once for the switch, again for the write — so each tab's stack
  /// updated its path twice per frame (`NavigationAuthority bound path tried to update
  /// multiple times per frame`).
  private static let storedTabKey = "selectedNavigationTab"
  private var storedTab: String {
    get { UserDefaults.standard.string(forKey: Self.storedTabKey) ?? "" }
    nonmutating set { UserDefaults.standard.set(newValue, forKey: Self.storedTabKey) }
  }
#if os(macOS)
  @State private var sidebarReselectGuard = SidebarReselectGuard()
  /// «Недосмотрено»'s Series / Films rows: closed until opened (Sasha, 2026-11-29), then
  /// remembered. Read once into `@State` and written on change, not `@AppStorage`: any
  /// defaults write would otherwise rebuild this whole view (the Mac toolbar hitch).
  @State private var unfinishedExpanded = UserDefaults.standard.bool(forKey: Self.unfinishedExpandedKey)
  private static let unfinishedExpandedKey = "sidebarUnfinishedExpanded"
  /// «Подборки»'s subcategory rows: closed at every launch (Sasha, 2026-12-06: «скрой по
  /// умолчанию подборки»), not remembered; opened only by the arrow, or at launch when a
  /// subcategory is the restored selection, so the selected row is never hidden.
  @State private var collectionsExpanded = false
  /// The section header under the pointer: its accessory (Edit menu, New Folder) shows
  /// only then, as Finder's and Music's header controls do (Sasha, 2026-11-30).
  @State private var hoveredSidebarHeader: String?
  /// The section whose Edit is on: its places all listed, each with a checkbox, as
  /// Music's and TV's «Edit» (Sasha, 2026-11-30).
  @State private var sidebarEditing: SidebarPlace.Group?
#endif
#if os(tvOS)
  /// Settings › Вкладки и Главная › Навигация: top tab bar (default) or the system
  /// sidebar. Written only from Settings, so observing it rebuilds nothing else.
  @AppStorage(TVNavigationStyle.storageKey) private var tvNavigationStyleRaw = TVNavigationStyle.tabBar.rawValue
#endif
#if !os(tvOS)
  @State private var newFolderPrompt = false
  @State private var newFolderName = ""
#endif
#if os(iOS) || os(visionOS)
  @State private var sizeClassSwap = SizeClassSwap()
  /// The section the iPhone's first tab shows, picked in its glass «Главная ⌄» menu.
  @State private var phoneSection = PhoneSection()
  /// The iPad sidebar's own Edit: which places are ticked and in what order, kept by the
  /// system's type. Place ticks mirror Settings › Боковое меню (`padTickedPlaces`).
  ///
  /// Read once into `@State` and written back on change — not `@AppStorage`. With nothing
  /// stored yet, `@AppStorage` answers every read with a new `TabViewCustomization` (a new
  /// `identifier` each time), so each evaluation of this view — the badge or the folders
  /// arriving, a section's chevron itself — handed the sidebar a "different" customization
  /// and it laid its sections out again, expanded: the chevron did nothing for the first
  /// seconds after launch (logged on the iPadOS 27.3 simulator, 2026-12-02).
  @State private var padCustomization = PadSidebarCustomization.load()

  /// How the sidebar orders the bookmark folders, as Music's Playlists sort. This device
  /// only: the key is not in `SyncedSettings` (Sasha, 2026-12-02).
  @AppStorage(BookmarkFolderSort.storageKey) private var padFolderSort = BookmarkFolderSort.recentlyUpdated
#endif

  var body: some View {
    modernTabs
#if DEBUG
      // `-PIRATICSwitchTabs home,search,reselect,…`: one section switch (or a choice of the
      // shown one again) every 8 s after launch, to
      // check that a section keeps what it had when you come back to it.
      // Unstructured and once per process: the switch itself can rebuild this view, and a
      // `.task` would be cancelled with it after the first step.
      .onAppear {
        guard !Self.switchPlanStarted,
              let plan = UserDefaults.standard.string(forKey: "PIRATICSwitchTabs") else { return }
        Self.switchPlanStarted = true
        let navigationState = navigationState
        Task { @MainActor in
          try? await Task.sleep(for: .seconds(16))
          for name in plan.split(separator: ",") {
            switch name {
            case "home": navigationState.selectedTab = .home
            case "search": navigationState.enterSearch()
            case "series": navigationState.selectedTab = .series
            case "reselect": navigationState.reselect(navigationState.selectedTab)
            default: break
            }
            try? await Task.sleep(for: .seconds(8))
          }
        }
      }
#endif
#if !os(tvOS)
      .onAppear { restoreSelectedTab() }
      .onChange(of: navigationState.selectedTab, initial: true) { _, tab in
        storedTab = Self.storageKey(for: tab) ?? storedTab
      }
      // A remembered folder that is gone falls back to Home once the folders are known.
      .onChange(of: sidebarFolders) { _, folders in
        if case .bookmark(let id) = navigationState.selectedTab, id != LocalBookmarkStore.folderID,
           !folders.isEmpty, !folders.contains(where: { $0.id == id }) {
          navigationState.selectBrowseTab(.home)
        }
      }
#endif
#if os(tvOS)
      // The one backdrop, behind the tab bar and every stack, and everything over it
      // transparent. The selected tab's path says whose picture is in front; the title's
      // page publishes what that picture is (`pageBackdrop`).
      .pageBackdropStage(front: navigationState.backdropFront,
                         live: navigationState.backdropLiveKeys)
#endif
      .presentsWhatsNew(isSignedIn: authState.phase == .signedIn)
      .onReceive(LocalBookmarkStore.shared.$hasBookmarks.removeDuplicates()) { hasLocalBookmarks = $0 }
#if os(macOS)
      // Outside the What's New modifier so `InfoPopupHost` is in its environment:
      // click outside or Escape dismisses, matching detail info sheets.
      .hostsInfoPopups()
#endif
      .environment(navigationState)
      .environment(errorHandler)
      .environment(\.usesTVUIKitPosters, FeatureFlags.tvUIKitPosters)
      .environment(\.mediaNavigation) { value in
        if let route = value as? Route {
          navigationState.push(route)
        }
      }
      .task(id: authState.phase) {
        // Signed out: the account's folder names leave the sidebar with it.
        guard authState.phase == .signedIn else {
          sessionEpoch &+= 1
          sidebarFolders = []
          sidebarSyncedAt = nil
          return
        }
        await loadSidebarChrome()
      }
      .onChange(of: navigationState.selectedTab) { _, _ in
        guard authState.phase == .signedIn else { return }
        Task { await syncSidebarFolders() }
      }
      // Back from the background: kino.pub may have new episodes, or the list changed on
      // another device. Same two-minute floor as a tab switch.
      .onChange(of: scenePhase) { _, phase in
        if phase == .background { NewEpisodesBackgroundRefresh.schedule() }
        guard phase == .active, authState.phase == .signedIn else { return }
        Task { await syncSidebarFolders() }
      }
      // DESIGN: offline / reachability banner when `networkMonitor.isOnline` flips false.
      .onChange(of: networkMonitor.isOnline) { _, _ in }
  }

#if !os(tvOS)
  private func restoreSelectedTab() {
#if DEBUG
    guard UserDefaults.standard.string(forKey: "PIRATICInitialTab") == nil,
          UserDefaults.standard.string(forKey: "PIRATICOpenItem") == nil,
          UserDefaults.standard.string(forKey: "PIRATICOpenTMDB") == nil else { return }
#endif
#if os(iOS) || os(visionOS)
    // iPhone opens on Home; the restored place is the sidebar's (iPad).
    guard usesPadShell else { return }
#endif
    guard navigationState.selectedTab == .home, var tab = Self.tab(forStorageKey: storedTab) else { return }
    // kino.pub's own subcategory rows are «Подборки» itself while it is connected.
    if hasSource, case .collectionsGroup(let id) = tab, GuestCollectionsView.SubcategoryInfo.find(id)?.isKinoPub == true {
      tab = .collections
    }
    // Without a source only what works without one is come back to (Downloads and the
    // kinds are sidebar places only, so not on iPhone's bar).
    guard hasSource || tab == .home
            || SidebarPlace.allCases.contains(where: { $0.tab == tab.stackTab && $0.worksWithoutSource }) else { return }
#if os(macOS)
    // A place unticked in the sidebar's Edit is not come back to; on the top-bar shell,
    // nor is one the bar has no tab for (Downloads, a Library row, a folder).
    guard sectionStore.isSidebarTabVisible(tab, withoutSource: !hasSource) else { return }
    guard FeatureFlags.macSidebarEnabled || activeBrowseTabs.contains(where: { $0.tab == tab }) else { return }
#endif
    navigationState.selectBrowseTab(tab)
  }

  /// Search and Settings are not places to come back to.
  static func storageKey(for tab: NavigationTabs) -> String? {
    switch tab {
    case .search, .settings: nil
    case .bookmark(let id): "bookmark:\(id)"
    case .home: "home"
    case .catalog: "catalog"
    case .movies: "movies"
    case .series: "series"
    case .collections: "collections"
    case .collectionsGroup(let id): "collections:\(id)"
    case .tv: "tv"
    case .library: "library"
    case .watchlist: "watchlist"
    case .recentlyWatched: "history"
    case .downloads: "downloads"
    case .bookmarks: "bookmarks"
    case .continueWatching: "continue"
    case .continueWatchingKind(let kind): "continue:\(kind.rawValue)"
    case .genres: "genres"
    case .shelf(let shelf): "shelf:\(shelf.rawValue)"
    }
  }

  static func tab(forStorageKey key: String) -> NavigationTabs? {
    if key.hasPrefix("bookmark:"), let id = Int(key.dropFirst("bookmark:".count)) { return .bookmark(id) }
    if key.hasPrefix("collections:") {
      let id = String(key.dropFirst("collections:".count))
      return GuestCollectionsView.SubcategoryInfo.find(id) == nil ? .collections : .collectionsGroup(id)
    }
    let all: [NavigationTabs] = [.home, .catalog, .movies, .series, .collections, .tv, .library, .watchlist,
                                 .recentlyWatched, .continueWatching, .genres, .downloads, .bookmarks]
      + MediaKindFilter.kinds.map { .continueWatchingKind($0) }
      + SidebarPlace.available.compactMap { $0.shelf.map { .shelf($0) } }
    return all.first { storageKey(for: $0) == key }
  }
#endif

  private var tabSelection: Binding<NavigationTabs> {
    Binding(
      get: {
#if os(macOS)
        // Search is not a tab on macOS — TabView only knows browse destinations.
        let tab = navigationState.selectedTab
        if tab == .search || tab == .settings {
          return navigationState.searchReturnTab ?? .home
        }
        return tab
#elseif os(iOS) || os(visionOS)
        // The iPad shell has no «Моё» page, only the sidebar section (2026-12-02): the
        // iPhone bar's Library, or a stored one, opens Подписки.
        let tab = navigationState.selectedTab
        return usesPadShell && tab == .library ? (hasSource ? .watchlist : .bookmarks) : tab
#else
        navigationState.selectedTab
#endif
      },
      set: { newValue in
#if os(macOS)
        if navigationState.selectedTab == .search {
          navigationState.selectBrowseTab(newValue)
          return
        }
#endif
        if newValue == .search {
#if os(iOS) || os(visionOS)
          // A phone turned between the wide bar and the bottom one (iPhone Air, Pro Max
          // in landscape): the new bar picked its Search tab by itself, and the title
          // page pushed on Home was lost with the switch (2026-11-16). Not the user's.
          if navigationState.selectedTab != .search, sizeClassSwap.isRecent { return }
#endif
          if navigationState.selectedTab == .search {
            navigationState.reselect(.search)
          } else {
            navigationState.enterSearch()
          }
          return
        }
        if newValue == navigationState.selectedTab {
          navigationState.reselect(newValue)
        } else {
          navigationState.selectedTab = newValue // Publishing changes from within view updates is not allowed, this will cause undefined behavior.
        }
      }
    )
  }

  // MARK: - The tab table

  /// A browse destination in bar order. Search and Settings are deliberately absent:
  /// they are the utility ends, and every platform places them differently.
  private struct TabSpec: Identifiable {
    let tab: NavigationTabs
    let title: LocalizedStringKey
    let systemImage: String
    var id: NavigationTabs { tab }
  }

  private var activeBrowseTabs: [TabSpec] {
    sectionStore.visibleBrowseTabs
      // No source: the bars keep what works without one (Home, Movies, Series, TV), as the
      // sidebars do (`SidebarPlace.worksWithoutSource`).
      .filter { hasSource || [.home, .movies, .series, .tv, .library].contains($0.tab) }
      .map { spec in
        // Without kino.pub the Library tab is the device's own «Закладки» (2026-12-06).
        if !hasSource, spec.tab == .library {
          return TabSpec(tab: .library, title: "Bookmarks", systemImage: "bookmark")
        }
        return TabSpec(tab: spec.tab, title: spec.titleKey, systemImage: spec.systemImage)
      }
  }

  @ViewBuilder
  private func content(for tab: NavigationTabs) -> some View {
#if os(macOS)
    // Search is not a tab here (see `macShell`) — it takes over the content of the tab
    // it was entered from, so the bar above it keeps standing. Exactly that one tab:
    // every tab root stays mounted on this shell, and answering "search" for all four
    // would stand up four `SearchView`s, each with its own catalog and its own fetch.
    if navigationState.selectedTab == .search, tab == (navigationState.searchReturnTab ?? .home) {
      searchContent
        .background(Color.Piratic.background)
    } else {
      browseContent(for: tab)
    }
#else
    browseContent(for: tab)
#endif
  }

  @ViewBuilder
  private func browseContent(for tab: NavigationTabs) -> some View {
    // Home, Movies and Series have TMDB's lists without kino.pub (`HomeCatalog`); the
    // rest are kino.pub's own and say so until it is connected (Sasha, 2026-12-03).
    switch tab {
    case .home: homeContent
    case .catalog: catalogContent.requiresKinoPub()
    case .movies: moviesContent
    case .series: seriesContent
#if os(tvOS)
    case .collections: collectionsContent.requiresKinoPub()
#else
    // Without kino.pub: TMDB's franchises, Trakt's lists and kino.pub's own, by the worker.
    case .collections:
      if hasSource { collectionsContent } else { GuestCollectionsView() }
#endif
    // The page where the viewer's own channels are added, so it is there without kino.pub.
    case .tv: tvContent
    // Anime, cartoons, documentaries and TV shows list TMDB by genre without kino.pub.
    case .shelf(let shelf):
      shelfContent(shelf).requiresKinoPub(!(shelf.kind.map(HomeCatalog.guestKinds.contains) ?? false))
    case .library where hasSource: libraryContent
    case .library:
      RouteStack(tab: .library) {
        LocalBookmarksView()
      }
#if os(iOS) || os(visionOS)
    case .watchlist: WatchlistView().requiresKinoPub()
#endif
    default: EmptyView()
    }
  }

  /// Glyph-only tab label. The title still ships as the accessibility label — dropping
  /// the text is a visual decision, not a reason for VoiceOver to announce nothing.
  private func glyph(_ systemImage: String, label: LocalizedStringKey) -> some View {
    Image(systemName: systemImage)
      .accessibilityLabel(Text(label))
  }

  // MARK: - TabView

  @ViewBuilder
  private var modernTabs: some View {
#if os(macOS)
    if FeatureFlags.macSidebarEnabled {
      macSidebarShell
    } else {
      macShell
    }
#elseif os(tvOS)
    if TVNavigationStyle(rawValue: tvNavigationStyleRaw) == .sidebar {
      tvSidebar
    } else {
      tvTabBar
    }
#elseif os(iOS) || os(visionOS)
    // Noted while the body is built, before the new bar exists and calls back.
    let _ = sizeClassSwap.note(horizontalSizeClass)
    if usesPadShell {
      padTabBar
    } else {
      phoneCompactTabBar
    }
#endif
  }

#if os(macOS)
  /// Browse tabs; trailing toolbar search lives on each tab's stack via
  /// `macToolbarSearch()` — never on `TabView` (that yields the giant under-tab field).
  /// Return in the field opens the Search results surface.
  /// Search fills the **content** of the tab it was entered from, rather than covering
  /// the shell. Laying it over the `TabView` also covered the tab bar, so typing in the
  /// toolbar field made Watch Now / Movies / Series / Library disappear — the one piece of
  /// chrome that says where you are, gone exactly when a result is about to take you
  /// somewhere else. The tabs stay drawn, the tab you came from stays selected, and
  /// `searchReturnTab` still owns the way back.
  private var macShell: some View {
    TabView(selection: tabSelection) {
      ForEach(activeBrowseTabs) { spec in
        browseTab(spec)
      }
    }
    .tabViewStyle(.tabBarOnly)
    .onAppear {
      if navigationState.selectedTab == .settings {
        navigationState.selectedTab = .home
      }
    }
  }
#endif

#if os(macOS)
  // MARK: - Mac sidebar

  /// The Apple TV app's shell (Sasha, 2026-10-30): one split view, a source-list sidebar
  /// on the left and the selected destination beside it. `NavigationSplitView` with a
  /// sidebar `List` is what AppKit draws there — `NSSplitView`, then an `NSOutlineView`
  /// named «Sidebar» with a row per item — the same tree the TV app's own sidebar has.
  ///
  /// Search, Home and the catalog without a header; the Library's places under it; every
  /// bookmark folder under Collections, the way the TV app lists playlists; the account
  /// at the foot. Settings is the Settings window (⌘,). Each destination keeps its own
  /// stack for pushes.
  private var macSidebarShell: some View {
    NavigationSplitView(columnVisibility: .constant(.all)) {
      VStack(spacing: 0) {
      List(selection: sidebarSelection) {
        // The field at the top of the sidebar is Search's way in, without the legacy chrome.
        if FeatureFlags.macLegacySearchChrome {
          Label("Search", systemImage: "magnifyingglass").tag(NavigationTabs.search)
            .sidebarReselect(.search, using: sidebarReselect)
        }
        // Home on its own, above the sections, as Music's and TV's Home are; what kino.pub
        // has is a section of its own under it (Sasha, 2026-11-30).
        Label("Home", systemImage: "house").tag(NavigationTabs.home)
          .sidebarReselect(.home, using: sidebarReselect)

        Section {
          ForEach(sidebarRows(.browse)) { place in
            if place == .collections {
              collectionsSidebarGroup(place)
            } else {
              macSidebarRow(place)
            }
          }
        } header: {
          macSidebarHeader("Catalog".localized, group: .browse)
        }

        // Signed in, the header (and its Edit) stays even with every place unticked.
        if hasSource || !sidebarRows(.library).isEmpty || sidebarEditing == .library {
        Section {
          ForEach(sidebarRows(.library)) { place in
            if place == .unfinished, sidebarEditing != .library {
              // kino.pub's unfinished lists as they are, not the Home row's ranking
              // (2026-11-29). Series / Films under it, as Mail lists its accounts under
              // All Inboxes.
              SidebarKindGroup(title: place.title,
                               systemImage: place.systemImage,
                               tag: .continueWatching,
                               kindTag: { .continueWatchingKind($0) },
                               isExpanded: unfinishedExpandedBinding,
                               reselect: sidebarReselect)
            } else {
              macSidebarRow(place)
            }
          }
        } header: {
          macSidebarHeader("Library".localized, group: .library)
        }
        }

        // Always there while kino.pub is, so Mail's «new folder» button in its header is
        // too; its folders are kino.pub's bookmarks.
        if hasSource {
        Section {
          ForEach(sidebarFolders, id: \.id) { folder in
            Label(folder.title, systemImage: "bookmark")
              .tag(NavigationTabs.bookmark(folder.id))
              .sidebarReselect(.bookmark(folder.id), using: sidebarReselect)
          }
          if showsLocalBookmarksRow {
            Label("LocalBookmarks_NotOnKinopub".localized, systemImage: "bookmark")
              .tag(NavigationTabs.bookmark(LocalBookmarkStore.folderID))
              .sidebarReselect(.bookmark(LocalBookmarkStore.folderID), using: sidebarReselect)
          }
        } header: {
          macSidebarHeader("BookmarkCollections".localized) {
            Button("New Folder", systemImage: "folder.badge.plus") {
              newFolderName = ""
              newFolderPrompt = true
            }
            .labelStyle(.iconOnly)
            .help(Text("New Folder".localized))
          }
        }
        } else {
          // Without kino.pub: the device's own list, synced by iCloud (Sasha, 2026-12-06:
          // «не скрывай»).
          Section {
            Label("Bookmarks".localized, systemImage: "bookmark")
              .tag(NavigationTabs.bookmarks)
              .sidebarReselect(.bookmarks, using: sidebarReselect)
          } header: {
            macSidebarHeader("BookmarkCollections".localized) { EmptyView() }
          }
        }
      }
      .listStyle(.sidebar)
      .environment(\.symbolVariants, .none)
      .newBookmarkFolderPrompt(isPresented: $newFolderPrompt, name: $newFolderName, create: createFolder)
        // Under the list, not over it: an inset let the last folder scroll beneath it.
        MacSidebarAccount(userService: appContext.userService)
      }
      // The TV app's download arrow at the top of the sidebar, beside the window's
      // buttons: there while something downloads; a click shows what (Sasha, 2026-11-16).
      .toolbar {
        if FeatureFlags.downloadsEnabled {
          ToolbarItem(placement: .automatic) {
            MacSidebarDownloadsItem(center: appContext.downloadsCenter) {
              navigationState.selectedTab = .downloads
            }
          }
        }
      }
      // SwiftUI's width is a preference the divider can still be dragged past, and the
      // sidebar could be dragged shut (Sasha, 2026-10-31). The TV app's is fixed: the
      // split view item itself is pinned.
      .background(MacFixedSidebar(width: Self.macSidebarWidth))
      // The TV app's sidebar is always there: no «Hide Sidebar» button in the toolbar
      // (Sasha, 2026-10-30), and nothing collapses it.
      .toolbar(removing: .sidebarToggle)
      // The TV app's width, and fixed as its is: its divider does not move. Last on the
      // column, with the search field on the split view and not in here: `.searchable`
      // on the column kept the width from the split view, whose limits stayed at 140 pt
      // and up — the sidebar came in at 144 and the pin moved it mid-layout.
      .navigationSplitViewColumnWidth(Self.macSidebarWidth)
    } detail: {
      // Focus lives in the page, not the list, as in Apple's own sidebar apps: the
      // selection then sits grey under bold type instead of the blue of a focused list,
      // and the keyboard works the page — Left / Right turn the Home hero (Sasha,
      // 2026-10-30). Taken on launch and after every pick in the sidebar.
      macSidebarDetail
        // Under the kino.pub sign-in sheet the page takes no clicks and no hover: the
        // window ignores clicks, but SwiftUI hover still fanned «Подборки» behind the sheet
        // (Sasha, 2026-12-03, again 12-06). Here, inside the column: the column is a
        // hosting view of its own, so the modifier on the whole split view never reached
        // the page — and there it dropped the sidebar's top inset, the search field
        // sliding up under the window's buttons the moment the sheet opened (12-05).
        .allowsHitTesting(!windowUnderModalSheet)
        // The column is a hosting view of its own: answer its size questions without
        // measuring the page (`SizeIndependentOfContent`).
        .sizeIndependentOfContent()
        // From the page too: a sidebar collapsed in an earlier session is hidden, and its
        // own probe may never come back into a window to open it again.
        .background(MacFixedSidebar(width: Self.macSidebarWidth))
        // Every page under the same window toolbar, as the TV app's: with nothing in it a
        // page had none, and switching between pages moved everything up and down by the
        // bar's height (Sasha, 2026-10-31). The picture of Home runs on up under it.
        //
        // The Settings gear is no longer here: on the shell its items came before every
        // page's own, so a page's buttons landed right of it and the gear moved from page
        // to page. Each page lays it over itself (`macSettingsGear`, RouteStack.swift), so
        // it is always the last item (Sasha, 2026-12-03).
        // Finder's Back / Forward for the whole window (`MacNavigationHistory`); not there
        // until there is somewhere to go. Outside the gear's toolbar: the outermost
        // modifier's items come first, at the leading end.
        .macNavigationHistoryToolbar()
        // `.edit`: focusable whatever the system's keyboard-navigation setting; the
        // default (`.activate`) takes focus only with Full Keyboard Access on, so the
        // page never held the keyboard and the arrows did not reach it.
        .focusable(interactions: .edit)
        .focusEffectDisabled()
        .focused($detailFocused)
        .environment(\.pageHoldsKeyboardFocus, detailFocused)
        // Key presses, not move commands: the scroll views inside take the arrows first.
        // A keyboard-focused card takes Left / Right and Return / Space itself
        // (`keyboardFocusCard`); what it leaves (the banner's Play is in no rail) turns
        // the banner.
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
          heroStep = HeroStepRequest(delta: press.key == .leftArrow ? -1 : 1)
          return .handled
        }
        // The rest of a scroll view's keys, which the page's focus would otherwise eat
        // with a beep (Sasha, 2026-11-04).
        .onKeyPress(keys: [.upArrow, .downArrow, .pageUp, .pageDown, .home, .end, .space]) { press in
          let kind: PageScrollRequest.Kind = switch press.key {
          case .upArrow: .lineUp
          case .downArrow: .lineDown
          case .pageUp: .pageUp
          case .home: .top
          case .end: .bottom
          case .space: press.modifiers.contains(.shift) ? .pageUp : .pageDown
          default: .pageDown
          }
          pageScroll = PageScrollRequest(kind)
          return .handled
        }
#if DEBUG
        // Checks of a scrolled page without the pointer or focus: the shell posts
        // `KINOPUBDebugPageScroll`, object `<pid>:<kind>` (lineDown, pageDown, bottom, top…)
        // — the pid, so another running copy of the app does not scroll with it.
        .onReceive(DistributedNotificationCenter.default()
          .publisher(for: Notification.Name("PIRATICDebugPageScroll"))) { note in
          let parts = (note.object as? String)?.split(separator: ":").map(String.init) ?? []
          guard parts.count == 2,
                parts[0] == String(ProcessInfo.processInfo.processIdentifier) else { return }
          let kind: PageScrollRequest.Kind? = switch parts[1] {
          case "lineUp": .lineUp
          case "lineDown": .lineDown
          case "pageUp": .pageUp
          case "pageDown": .pageDown
          case "top": .top
          case "bottom": .bottom
          default: nil
          }
          if let kind { pageScroll = PageScrollRequest(kind) }
        }
#endif
        // The toolbar's strip drags the window whatever the page has scrolled under it:
        // cards and rails there took the mouse, and the window would not move (Sasha,
        // 2026-11-05). Under the toolbar's own items, which keep their clicks.
        .overlay(alignment: .top) { MacToolbarDragStrip() }
        .background { MacNavigationHistoryRecorder() }
        .onAppear { navigationState.macHistory.placeLabel = macPlaceLabel }
        .focusedSceneValue(\.macNavigation, navigationState)
        .environment(\.heroStepRequest, heroStep)
        .environment(\.pageScrollRequest, pageScroll)
        .environment(\.macLargePageTitles, MacLargePageTitleSwitch.isOn)
        .onAppear { detailFocused = true }
        .onChange(of: navigationState.selectedTab) {
          if navigationState.selectedTab != .search { detailFocused = true }
        }
    }
    .modifier(MacSidebarSearchIfOn())
    // Signed in, kino.pub's own subcategory rows leave the sidebar: their page is
    // «Подборки» itself.
    .onChange(of: hasSource) { _, signedIn in
      // The device's «Закладки» row is the guest's; signed in, the folders take its place.
      if signedIn, navigationState.selectedTab == .bookmarks {
        navigationState.selectedTab = .home
      }
      if signedIn, case .collectionsGroup(let id) = navigationState.selectedTab,
         GuestCollectionsView.SubcategoryInfo.find(id)?.isKinoPub == true {
        navigationState.selectedTab = .collections
      }
    }
  }

  /// A click on the row already selected: back to its root, or up to its top. The list
  /// does not report it (the selection does not change), so each row also sees its own
  /// clicks — and ignores the one that just selected it.
  private func sidebarReselect(_ tab: NavigationTabs) {
    guard tab == navigationState.selectedTab,
          sidebarReselectGuard.allows(at: .now) else { return }
    navigationState.reselect(tab)
  }

#if os(macOS)
  /// A section's places: the kept ones, or every one while its Edit is on.
  private func sidebarRows(_ group: SidebarPlace.Group) -> [SidebarPlace] {
    let places = SidebarPlace.places(in: group).filter(isAvailable)
    if sidebarEditing == group { return places }
    return places.filter { isShown($0) }
  }

  /// One row shape in and out of Edit, as the TV app's: the checkbox comes and goes
  /// before the same label, so the row keeps its identity and nothing is rebuilt.
  /// The checkbox column lines up with the section header (Sasha, 2026-12-01).
  private func macSidebarRow(_ place: SidebarPlace) -> some View {
    let editing = sidebarEditing == place.group
    return HStack(spacing: 6) {
      if editing {
        Toggle(place.title, isOn: sidebarPlaceBinding(place))
          .toggleStyle(.checkbox)
          .labelsHidden()
          .tint(.accentColor)
      }
      Label(place.title, systemImage: place.systemImage)
    }
    .padding(.leading, editing ? Self.sidebarCheckboxOutdent : 0)
    .badge(editing ? 0 : sidebarBadge(place))
    .tag(place.tab)
    .sidebarReselect(place.tab, using: sidebarReselect)
  }

  /// «Подборки» with its arrow always there, signed in or not (Sasha, 2026-12-05: «давай в
  /// подборках тогда сделаем это стрелкой всегда будет стрелка»): the subcategories the
  /// page's own left column had — TMDB › Франшизы, Trakt › Популярные / В тренде, kino.pub ›
  /// Популярные / Категории — are rows under it. An arrow in the list is also what moves
  /// every row's content in; without one (signed out, «Недосмотрено» gone) Edit's checkboxes
  /// sat against the sidebar's edge. So the arrow stays in Edit too, closed.
  private func collectionsSidebarGroup(_ place: SidebarPlace) -> some View {
    let editing = sidebarEditing == place.group
    return DisclosureGroup(isExpanded: editing ? .constant(false) : collectionsExpandedBinding) {
      if !editing {
        GuestCollectionsSidebarRows(withKinoPub: hasSource, reselect: sidebarReselect)
      }
    } label: {
      macSidebarRow(place)
    }
    .onAppear {
      if case .collectionsGroup = navigationState.selectedTab { collectionsExpanded = true }
    }
  }

  private var collectionsExpandedBinding: Binding<Bool> {
    Binding(
      get: { collectionsExpanded },
      set: { open in
        guard open != collectionsExpanded else { return }
        collectionsExpanded = open
      }
    )
  }

  /// How far a row's content starts in from its section header's text; the TV app's
  /// checkboxes sit under the header's first letter.
  private static let sidebarCheckboxOutdent: CGFloat = -10

  /// A section header with Music's Edit / Done.
  private func macSidebarHeader(_ title: String, group: SidebarPlace.Group) -> some View {
    macSidebarHeader(title, pinned: sidebarEditing == group) {
      Button(sidebarEditing == group ? "Done".localized : "Edit".localized) {
        // No animation: the TV app swaps straight to Edit; animated, the list
        // faded every row out and back in.
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { sidebarEditing = sidebarEditing == group ? nil : group }
      }
    }
  }

  /// The section's name, and its accessory at the trailing end only while the pointer is
  /// over the header, drawn in the header's own style: plain, secondary, no button chrome.
  /// `pinned` keeps it shown regardless (Done, while editing).
  private func macSidebarHeader(_ title: String, pinned: Bool = false,
                                @ViewBuilder accessory: () -> some View) -> some View {
    let hovered = pinned || hoveredSidebarHeader == title
    return HStack {
      Text(title)
      Spacer()
      accessory()
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .opacity(hovered ? 1 : 0)
        .allowsHitTesting(hovered)
    }
    // The header runs to the column's edge; the accessory sits in from it.
    .padding(.trailing, 8)
    .contentShape(Rectangle())
    .onHover { inside in
      if inside {
        hoveredSidebarHeader = title
      } else if hoveredSidebarHeader == title {
        hoveredSidebarHeader = nil
      }
    }
    // A touch has no hover: a finger's tap on the header shows its accessory without
    // pressing it, and it stays until another header is tapped or the pointer comes back
    // (HIG Pointing devices › Touch support for hidden controls: Finder's sidebar).
    .onDirectTouchTap { hoveredSidebarHeader = title }
  }

  private func sidebarPlaceBinding(_ place: SidebarPlace) -> Binding<Bool> {
    Binding(
      get: { isShown(place) },
      set: { visible in
        sectionStore.setSidebarPlaceVisible(visible, place)
        // The page of a place just hidden gives way to Home.
        if !visible, SidebarPlace.place(for: navigationState.selectedTab) == place {
          navigationState.selectBrowseTab(.home)
        }
      }
    )
  }
#endif


#if os(macOS)
  /// The TV app's sidebar column, fixed.
  static let macSidebarWidth: CGFloat = 220
#endif

#if os(macOS)
  /// A sidebar place's name and glyph as the sidebar shows them, for the Back / Forward
  /// menus.
  private func macPlaceLabel(_ tab: NavigationTabs) -> (title: String, systemImage: String) {
    if tab == .home { return ("Home".localized, "house") }
    if tab == .catalog { return ("Catalog".localized, "square.grid.2x2") }
    if let place = SidebarPlace.available.first(where: { $0.tab == tab }) {
      return (place.title, place.systemImage)
    }
    switch tab {
    case .search:
      let query = navigationState.macSearchFieldText.trimmingCharacters(in: .whitespacesAndNewlines)
      return (query.isEmpty ? "Search".localized : query, "magnifyingglass")
    case .genres: return ("SidebarGenres".localized, "square.stack.3d.down.right")
    case .watchlist: return ("Library_Subscriptions".localized, "bell")
    case .continueWatching: return ("Library_Unfinished".localized, "play.circle")
    case .continueWatchingKind(let kind):
      return ("Library_Unfinished".localized + " › " + kind.title, kind.systemImage)
    case .collectionsGroup(let id):
      let info = GuestCollectionsView.SubcategoryInfo.find(id)
      return (info?.sidebarTitle ?? "Bundles".localized, info?.symbol ?? "rectangle.3.group")
    case .recentlyWatched: return ("History".localized, "clock.arrow.circlepath")
    case .downloads: return ("Downloaded".localized, "arrow.down.circle")
    case .bookmark(let id):
      return (sidebarFolders.first(where: { $0.id == id })?.title ?? "Bookmarks".localized, "bookmark")
    default: return ("Home".localized, "house")
    }
  }
#endif

  /// The outline form of a tab glyph: «house.fill» → «house».
  static func outlineSymbol(_ name: String) -> String {
    name.hasSuffix(".fill") ? String(name.dropLast(".fill".count)) : name
  }

  /// Open when a child row is the selection (restored at launch), so it is never hidden.
  private var unfinishedExpandedBinding: Binding<Bool> {
    Binding(
      get: {
        if case .continueWatchingKind = navigationState.selectedTab { return true }
        return unfinishedExpanded
      },
      set: { open in
        guard open != unfinishedExpanded else { return }
        unfinishedExpanded = open
        UserDefaults.standard.set(open, forKey: Self.unfinishedExpandedKey)
      }
    )
  }

  /// «Недосмотрено»'s filter is the sidebar row: the toolbar control selects the row.
  private var unfinishedKindFromSidebar: Binding<MediaKindFilter> {
    Binding(
      get: {
        if case .continueWatchingKind(let kind) = navigationState.selectedTab { return kind }
        return .all
      },
      set: { kind in
        navigationState.selectedTab = kind == .all ? .continueWatching : .continueWatchingKind(kind)
      }
    )
  }

  private var sidebarSelection: Binding<NavigationTabs?> {
    Binding(
      get: { navigationState.selectedTab },
      set: { tab in
        guard let tab else { return }
        if tab == navigationState.selectedTab {
          sidebarReselect(tab)
          return
        }
        sidebarReselectGuard.pickedAt = .now
        // A row beside the one shown on the same stack (Подборки › Trakt, Недосмотрено ›
        // Фильмы) opens at its root, not under a page pushed from the other row.
        let shown = navigationState.selectedTab
        if shown.stackTab == tab.stackTab {
          navigationState.popToRoot(for: tab.stackTab)
        }
        // A plain switch: every section keeps its stack, and Search its query and
        // results. `selectBrowseTab` empties Search on the way out — the tab bar's
        // «leave Search» gesture, not a sidebar's (Sasha, 2026-10-31).
        if tab == .search {
          navigationState.enterSearch()
        } else {
          navigationState.selectedTab = tab
        }
      }
    )
  }

  @ViewBuilder
  private var macSidebarDetail: some View {
    switch navigationState.selectedTab {
    case .search:
      searchContent
    case .watchlist:
      WatchlistView().requiresKinoPub()
    // One branch for the page and its narrowed rows: the page (and its loaded cards)
    // stays while the sidebar moves between them; only the filter changes.
    case .continueWatching, .continueWatchingKind:
      RouteStack(tab: .continueWatching) {
        UnfinishedListView.make(context: appContext, authState: authState, errorHandler: errorHandler,
                                kind: unfinishedKindFromSidebar)
      }
      .requiresKinoPub()
    case .recentlyWatched:
      RouteStack(tab: .recentlyWatched) {
        HistoryView()
      }
      .requiresKinoPub()
    case .genres:
      genresContent
    // kino.pub's own page signed in; a subcategory row (and the page without kino.pub)
    // is the worker's lists (`GuestCollectionsView`).
    case .collections where hasSource:
      collectionsContent
    case .collections:
      GuestCollectionsView(subcategory: nil)
    case .collectionsGroup(let id):
      GuestCollectionsView(subcategory: id)
    case .downloads:
      DownloadsView()
    case .bookmarks where !hasSource:
      RouteStack(tab: .bookmarks) {
        LocalBookmarksView()
      }
    case .bookmark(LocalBookmarkStore.folderID):
      RouteStack(tab: .bookmark(LocalBookmarkStore.folderID)) {
        LocalBookmarksView(title: "LocalBookmarks_NotOnKinopub".localized)
      }
    case .bookmark(let id):
      if let folder = sidebarFolders.first(where: { $0.id == id }) {
        RouteStack(tab: .bookmark(id)) {
          BookmarkView(model: BookmarkModel(bookmark: folder,
                                            itemsService: appContext.contentService,
                                            errorHandler: errorHandler))
        }
        .requiresKinoPub()
        .id(id)
      } else {
        homeContent
      }
    case let tab:
      browseContent(for: tab)
    }
  }
#endif

#if os(tvOS)
  /// Top tab bar — Search is first (left of Home), not `role: .search` (that pins
  /// trailing).
  ///
  /// The browse tabs pass a bare `Text`: `Tab("Title", systemImage:)` gives every tab an
  /// icon+label chip, which is what a 10-foot bar must not be. Only the two utility ends
  /// are glyphs.
  ///
  /// Search chrome (field, keyboard, filters) is stood up when this tab bar is created
  /// — not lazily on first visit of the Search tab. Catalog items load in the
  /// background on the same session (`TVSearchTabModel`).
  private var tvTabBar: some View {
    TVSearchSessionContainer(catalog: makeSearchCatalog()) { session in
      TabView(selection: tabSelection) {
        Tab(value: NavigationTabs.search) {
          SearchView(catalog: session.catalog)
            .requiresKinoPub()
        } label: {
          glyph("magnifyingglass", label: "Search")
        }

        ForEach(activeBrowseTabs) { spec in
          Tab(value: spec.tab) {
            content(for: spec.tab)
          } label: {
            Text(spec.title)
          }
        }

        Tab(value: NavigationTabs.settings) {
          settingsContent
        } label: {
          glyph("gear", label: "Settings")
        }
      }
      .tabViewStyle(.tabBarOnly)
    }
    .onAppear { leavePlaceTheBarLacks() }
  }

  /// The Apple TV app's own sidebar, as an option (Sasha, 2026-12-01; Plozz offers both):
  /// `TabView` `.sidebarAdaptable`, which on tvOS is always the sidebar. Search on top,
  /// Home, then the sections the Mac sidebar has — «Каталог», «Библиотека», the bookmark
  /// folders — and Settings last.
  ///
  /// The places are the ones ticked in Settings › Вкладки и Главная › Боковое меню: tvOS
  /// has no `TabViewCustomization` and no `defaultVisibility` (both
  /// `@available(tvOS, unavailable)`, AppleTVOS27.3 SDK), so the sidebar has no Edit of its
  /// own, and a hidden place is simply not built. A Library row is that one Library
  /// section full width (`LibraryModel.pinned`): the sidebar is its list of sections.
  private var tvSidebar: some View {
    TVSearchSessionContainer(catalog: makeSearchCatalog()) { session in
      TabView(selection: tabSelection) {
        Tab("Search", systemImage: "magnifyingglass", value: NavigationTabs.search, role: .search) {
          SearchView(catalog: session.catalog)
            .requiresKinoPub()
        }

        Tab("Home", systemImage: "house", value: NavigationTabs.home) {
          content(for: .home)
        }

        TabSection("Catalog".localized) {
          ForEach(tvSidebarPlaces(.browse)) { place in
            Tab(place.title, systemImage: place.systemImage, value: place.tab) {
              content(for: place.tab)
            }
          }
        }

        TabSection("Library".localized) {
          ForEach(tvSidebarPlaces(.library)) { place in
            Tab(place.title, systemImage: place.systemImage, value: place.tab) {
              if let section = place.librarySection {
                pinnedLibrary(section, tab: place.tab)
                  .requiresKinoPub(!place.worksWithoutSource)
              }
            }
          }
        }

        // kino.pub's bookmarks: not in the menu until it is connected (tvOS has no
        // `TabContent.hidden`).
        if hasSource {
        TabSection("BookmarkCollections".localized) {
          Tab("Library_AllBookmarks".localized, systemImage: "bookmark", value: NavigationTabs.bookmarks) {
            pinnedLibrary(.allBookmarks, tab: .bookmarks)
              .requiresKinoPub()
          }
          ForEach(sidebarFolders, id: \.id) { folder in
            Tab(folder.title, systemImage: "folder", value: NavigationTabs.bookmark(folder.id)) {
              pinnedLibrary(.folder(folder.id), tab: .bookmark(folder.id))
                .requiresKinoPub()
            }
          }
          if showsLocalBookmarksRow {
            Tab("LocalBookmarks_NotOnKinopub".localized, systemImage: "folder",
                value: NavigationTabs.bookmark(LocalBookmarkStore.folderID)) {
              RouteStack(tab: .bookmark(LocalBookmarkStore.folderID)) {
                LocalBookmarksView(title: "LocalBookmarks_NotOnKinopub".localized)
              }
            }
          }
        }
        } else {
          // Without kino.pub: the device's own list, synced by iCloud.
          Tab("Bookmarks".localized, systemImage: "bookmark", value: NavigationTabs.bookmarks) {
            RouteStack(tab: .bookmarks) {
              LocalBookmarksView()
            }
          }
        }

        Tab("Settings", systemImage: "gear", value: NavigationTabs.settings) {
          settingsContent
        }
      }
      .tabViewStyle(.sidebarAdaptable)
    }
  }

  private func tvSidebarPlaces(_ group: SidebarPlace.Group) -> [SidebarPlace] {
    SidebarPlace.places(in: group).filter { isAvailable($0) && isShown($0) }
  }

  /// One Library section as a sidebar place: its grid alone, on a stack of its own.
  private func pinnedLibrary(_ section: LibrarySection, tab: NavigationTabs) -> some View {
    LibraryShellView(
      model: LibraryModel(contentService: appContext.contentService,
                          actionsService: appContext.actionsService,
                          authState: authState,
                          errorHandler: errorHandler,
                          pinned: section),
      catalog: LibrarySectionCatalog(contentService: appContext.contentService,
                                     authState: authState,
                                     errorHandler: errorHandler),
      stackTab: tab
    )
  }

  /// Back on the top bar from the sidebar, a place the bar has no tab for (a Library row,
  /// a folder, a kind) would leave nothing selected: Home instead.
  private func leavePlaceTheBarLacks() {
    let tab = navigationState.selectedTab
    guard tab != .search, tab != .settings,
          !activeBrowseTabs.contains(where: { $0.tab == tab }) else { return }
    navigationState.selectBrowseTab(.home)
  }
#endif

#if os(iOS) || os(visionOS)
  /// iPad top tab bar / sidebar. No Settings tab: it is a sheet from the gear.
  ///
  /// Search deliberately does **not** use `Tab(role: .search)` here — that role pins it
  /// trailing, which put the two utility tabs at the same end and read as an
  /// afterthought. iPhone keeps the role (bottom-bar HIG).
  /// iPad: the system's adaptive sidebar (`.sidebarAdaptable`), as Apple's own iPad apps
  /// build it (Sasha, 2026-10-30) — the top tabs, and the same Library and Collections
  /// sections as the Mac sidebar when it is open. Compact width falls back to the tab bar.
  private var padTabBar: some View {
    TabView(selection: tabSelection) {
      Tab("Search", systemImage: "magnifyingglass", value: NavigationTabs.search, role: .search) {
        searchContent
      }
      .customizationID("place.search")
      .customizationBehavior(.disabled, for: .sidebar, .tabBar)

      Tab("Home", systemImage: "house", value: NavigationTabs.home) {
        content(for: .home)
      }
      .customizationID("place.home")
      .customizationBehavior(.disabled, for: .sidebar, .tabBar)

      // Подписки and Закладки are the viewer's two lists, top-level beside Home in the
      // sidebar and the bar alike (Sasha, 2026-12-02: «подписки видеть вверху как минимум
      // и закладки»). Always there: Edit neither hides nor moves them.
      Tab("Library_Subscriptions".localized, systemImage: SidebarPlace.subscriptions.systemImage,
          value: NavigationTabs.watchlist) {
        padPlaceContent(.subscriptions)
      }
      .badge(unwatchedEpisodesCount)
      .customizationID("tab.subscriptions")
      .customizationBehavior(.disabled, for: .sidebar, .tabBar)
      .hidden(!hasSource)

      Tab("Bookmarks".localized, systemImage: "bookmark", value: NavigationTabs.bookmarks) {
        if hasSource {
          BookmarksView(catalog: BookmarksCatalog(itemsService: appContext.contentService,
                                                  authState: authState,
                                                  errorHandler: errorHandler))
            .requiresKinoPub()
        } else {
          // Without kino.pub: the device's own list, synced by iCloud (Sasha, 2026-12-06).
          RouteStack(tab: .bookmarks) {
            LocalBookmarksView()
          }
        }
      }
      .customizationID("tab.bookmarks")
      .customizationBehavior(.disabled, for: .sidebar, .tabBar)

      // What kino.pub has, under the lists as on the Mac. Top-level tabs, not a
      // `TabSection`, so the viewer can still drag one into the bar; by default they are
      // sidebar rows only, and the optional ones wait unticked in its Edit.
      ForEach(SidebarPlace.places(in: .browse)) { place in
        Tab(place.title, systemImage: place.systemImage, value: place.tab) {
          padPlaceContent(place)
        }
        .customizationID(Self.padCustomizationID(place))
        .defaultVisibility(place.defaultVisible ? .automatic : .hidden, for: .sidebar)
        .defaultVisibility(.hidden, for: .tabBar)
        .hidden(!isAvailable(place))
      }

      // «Моё»: the rest of the viewer's places, a plain section the system collapses with
      // its own chevron. Sidebar only — the bar keeps Главная · Подписки · Закладки · Поиск.
      TabSection("TabLibrary".localized) {
        ForEach(Self.padMinePlaces) { place in
          Tab(place.title, systemImage: place.systemImage, value: place.tab) {
            padPlaceContent(place)
          }
          .badge(sidebarBadge(place))
          .customizationID(Self.padCustomizationID(place))
          .defaultVisibility(place.defaultVisible ? .automatic : .hidden, for: .sidebar)
          .hidden(!isAvailable(place))
        }
      }
      .customizationID("section.mine")
      .defaultVisibility(.hidden, for: .tabBar)

      // The folders in the chosen order, «New Folder» last (Music's Playlists). Always
      // there, so «New Folder» is too; every folder at once is Закладки above.
      TabSection("BookmarkCollections".localized) {
        ForEach(padFolderSort.sorted(sidebarFolders), id: \.id) { folder in
          Tab(folder.title, systemImage: "bookmark", value: NavigationTabs.bookmark(folder.id)) {
            RouteStack(tab: .bookmark(folder.id)) {
              BookmarkView(model: BookmarkModel(bookmark: folder,
                                                itemsService: appContext.contentService,
                                                errorHandler: errorHandler))
            }
            .requiresKinoPub()
          }
          .customizationID("folder.\(folder.id)")
          // Their order is the sort's: an order dragged in Edit would be kept by the
          // customization and outrank every later choice in the menu.
          .customizationBehavior(.disabled, for: .sidebar, .tabBar)
        }
        Tab("LocalBookmarks_NotOnKinopub".localized, systemImage: "bookmark",
            value: NavigationTabs.bookmark(LocalBookmarkStore.folderID)) {
          RouteStack(tab: .bookmark(LocalBookmarkStore.folderID)) {
            LocalBookmarksView(title: "LocalBookmarks_NotOnKinopub".localized)
          }
        }
        .customizationID("folder.local")
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)
        .hidden(!showsLocalBookmarksRow)
      }
      .customizationID("section.folders")
      .defaultVisibility(.hidden, for: .tabBar)
      .hidden(!hasSource)
      // The order is the header's menu: touch and hold «Коллекции». SwiftUI has no header
      // accessory for a sidebar section (a view passed as `TabSection`'s header is drawn
      // as its text alone), and a `Menu` among `sectionActions` is a row that does
      // nothing (`UITabGroup.sidebarActions` takes plain `UIAction`s) — so not Music's
      // ↑↓ button, but the section's own context menu (iPadOS 27.3 SDK, 2026-12-02).
      .contextMenu {
        Picker("Sort_By".localized, systemImage: "arrow.up.arrow.down", selection: $padFolderSort) {
          ForEach(BookmarkFolderSort.allCases) { sort in
            Text(sort.title).tag(sort)
          }
        }
        .pickerStyle(.inline)
      }
      .sectionActions {
        Button("New Folder", systemImage: "folder.badge.plus") {
          newFolderName = ""
          newFolderPrompt = true
        }
      }
      // No Settings tab: Settings is the sheet the Home banner's and Library's gear open,
      // as on iPhone (Sasha, 2026-11-16: «никакого таба»).
    }
    .tabViewStyle(.sidebarAdaptable)
    .tabViewCustomization($padCustomization)
    .onChange(of: padCustomization) { _, value in PadSidebarCustomization.save(value) }
    // One tick per place: Settings › Боковое меню and the sidebar's own Edit write the
    // same `SectionVisibilityStore` value. Settings leads when the shell appears; after
    // that whichever side changed is copied to the other (equal values write nothing).
    // Both stay on this device: neither key is in `SyncedSettings` (Mac and iPad menus differ).
    .onAppear { copySidebarSettingsToPadEdit() }
    .onChange(of: padSettingsVisibility) { copySidebarSettingsToPadEdit() }
    .onChange(of: padEditVisibility) { _, edit in copyPadEditToSidebarSettings(edit) }
    .newBookmarkFolderPrompt(isPresented: $newFolderPrompt, name: $newFolderName, create: createFolder)
    // Always visible for now (2026-08-09) — the system's scroll-driven minimize was
    // reading as random fade in/out. Revisit once detail-page choreography settles.
#if os(iOS)
    .tabBarMinimizeBehavior(.never)
#endif
  }

  /// «Моё»'s rows: the viewer's places but Подписки, a top-level tab here.
  private static var padMinePlaces: [SidebarPlace] {
    SidebarPlace.places(in: .library).filter { $0 != .subscriptions }
  }

  /// The places both the iPad sidebar's Edit and Settings tick. Подписки is not one: it is
  /// a tab of its own, always there.
  private static var padTickedPlaces: [SidebarPlace] {
    SidebarPlace.places(in: .browse) + padMinePlaces
  }

  private static func padCustomizationID(_ place: SidebarPlace) -> String { "place.\(place.rawValue)" }

  private var padSettingsVisibility: [Bool] {
    Self.padTickedPlaces.map { isShown($0) }
  }

  /// What the Edit shows now; `.automatic` is the place's `defaultVisibility`.
  private var padEditVisibility: [Bool] {
    Self.padTickedPlaces.map { place in
      switch padCustomization[sidebarVisibility: Self.padCustomizationID(place)] {
      case .visible: true
      case .hidden: false
      default: place.defaultVisible
      }
    }
  }

  private func copySidebarSettingsToPadEdit() {
    let wanted = padSettingsVisibility
    let shown = padEditVisibility
    for (index, place) in Self.padTickedPlaces.enumerated() where wanted[index] != shown[index] {
      padCustomization[sidebarVisibility: Self.padCustomizationID(place)] = wanted[index] ? .visible : .hidden
    }
  }

  /// A place the store refuses to hide (the last browse tab) comes back in the Edit
  /// through `copySidebarSettingsToPadEdit`.
  private func copyPadEditToSidebarSettings(_ edit: [Bool]) {
    for (place, shown) in zip(Self.padTickedPlaces, edit) where isShown(place) != shown {
      sectionStore.setSidebarPlaceVisible(shown, place)
    }
  }

  /// The iPad's sidebar shell, only on an iPad at regular width. A Pro Max / Air turned to
  /// landscape is regular width too, but it is still a phone: it keeps the same bottom
  /// tabs it had in portrait, as the App Store does — the sidebar's places (TV, Подборки,
  /// «Ещё») are not something the viewer asked for there, and the nav bar laid out for
  /// the iPad's top tabs drew the back button and the title on two rows (Sasha, 2026-11-30).
  private var usesPadShell: Bool {
    UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
  }

  @ViewBuilder
  private func padPlaceContent(_ place: SidebarPlace) -> some View {
    switch place {
    case .genres:
      genresContent
    case .subscriptions:
      WatchlistView().requiresKinoPub()
    case .unfinished:
      RouteStack(tab: .continueWatching) {
        UnfinishedListView.make(context: appContext, authState: authState, errorHandler: errorHandler)
      }
      .requiresKinoPub()
    case .history:
      RouteStack(tab: .recentlyWatched) { HistoryView() }.requiresKinoPub()
    case .downloads:
      DownloadsView()
    default:
      content(for: place.tab)
    }
  }

  /// iPhone bottom bar — content tabs + pinned trailing Search (`Tab(role: .search)`).
  private var phoneCompactTabBar: some View {
    TabView(selection: tabSelection) {
      ForEach(activeBrowseTabs) { spec in
        if spec.tab == .home, FeatureFlags.phoneSectionMenuEnabled {
          phoneSectionTab
        } else {
          browseTab(spec)
        }
      }

      // With Library in the bar, Settings is its gear (`LibraryView`), as in Sasha's
      // layout (2026-10-30); a bar without Library keeps the tab.
      if !SectionVisibilityStore.shared.isTabVisible(.library) {
        Tab("Settings", systemImage: "gear", value: NavigationTabs.settings) {
          settingsContent
        }
      }

      Tab(value: NavigationTabs.search, role: .search) {
        searchContent
      } label: {
        Label("Search", systemImage: "magnifyingglass")
      }
    }
    // Always visible for now (2026-08-09) — see `padTabBar`.
#if os(iOS)
    .tabBarMinimizeBehavior(.never)
#endif
    .modifier(PhoneSectionSync(section: phoneSection,
                               barTabs: Set(activeBrowseTabs.map(\.tab))))
  }

  /// The first tab: Home, or the section its menu switched it to — named and drawn as
  /// that section, whose own stack it is, so a push lands where the page is.
  @TabContentBuilder<NavigationTabs>
  private var phoneSectionTab: some TabContent<NavigationTabs> {
    let place = phoneSection.place
    Tab(place?.title ?? "Home".localized, systemImage: place?.systemImage ?? "house",
        value: phoneSection.tab) {
      Group {
        if let place {
          padPlaceContent(place)
        } else {
          content(for: .home)
        }
      }
      .environment(\.phoneSection, phoneSection)
    }
  }
#endif

#if !os(tvOS)
  /// One browse tab with its badge. Split out because `TabContent.badge` is
  /// `@available(tvOS, unavailable)` — the TV bar builds its tabs without this.
  @TabContentBuilder<NavigationTabs>
  private func browseTab(_ spec: TabSpec) -> some TabContent<NavigationTabs> {
    if spec.tab == .watchlist {
      Tab(spec.title, systemImage: spec.systemImage, value: spec.tab) {
        tabRoot(spec.tab)
      }
      .badge(unwatchedEpisodesCount)
    } else {
      Tab(spec.title, systemImage: spec.systemImage, value: spec.tab) {
        tabRoot(spec.tab)
      }
    }
  }

  /// On the Mac each tab is a hosting view of its own that asks its content for a minimum
  /// size on every layout pass; answer that without measuring the page.
  @ViewBuilder
  private func tabRoot(_ tab: NavigationTabs) -> some View {
#if os(macOS)
    content(for: tab).sizeIndependentOfContent()
#else
    content(for: tab)
#endif
  }
#endif

  // MARK: - Badges

  /// Episodes out and not yet watched, across every followed serial — never the number of
  /// serials. Read from `WatchingListCache` as it changes, the very number «Новые серии»
  /// puts under its title. The Library badge it replaces added the number of followed
  /// serials to the number of titles in every bookmark folder: a sum of two unrelated
  /// counts (Sasha, 2026-10-30). Zero shows no badge.
  private var unwatchedEpisodesCount: Int { WatchingListCache.shared.followedEpisodeTotal ?? 0 }

  /// A sidebar row's count: new episodes on «Подписки», downloads on «Загружено».
  private func sidebarBadge(_ place: SidebarPlace) -> Int {
    switch place {
    case .subscriptions: unwatchedEpisodesCount
    case .downloads: FeatureFlags.downloadsEnabled ? downloadsBadge.count : 0
    default: 0
    }
  }

  // MARK: - Tab roots

#if !os(tvOS)
  /// kino.pub's own search with its filters while it is connected; without it, TMDB's films,
  /// series and people (with Trakt's hits) through the worker — never «Нужен kino.pub» here.
  @ViewBuilder
  private var searchContent: some View {
    if authState.phase == .signedIn {
      SearchView(catalog: sectionModels.model("search") { makeSearchCatalog() })
    } else {
      GuestSearchView()
    }
  }
#endif

  private func makeSearchCatalog() -> LibraryCatalog {
#if os(tvOS)
    // Results from the third character (the first two only complete the query); the
    // filter row's picks come back after a relaunch, the typed text does not.
    LibraryCatalog(itemsService: appContext.contentService,
                   authState: authState,
                   errorHandler: errorHandler,
                   query: initialSearchQuery,
                   minimumQueryLength: 3,
                   savedFilterKey: "search.filter",
                   searchesEveryField: true)
#else
    LibraryCatalog(itemsService: appContext.contentService,
                   authState: authState,
                   errorHandler: errorHandler,
                   query: initialSearchQuery)
#endif
  }

  /// What the user has already typed by the time the search surface is built. Only
  /// macOS has anywhere to type before it exists — the field is in the window toolbar,
  /// on every tab. Without this the first load runs query-less and answers with the
  /// unfiltered catalogue; `LibraryCatalog`'s doc comment has the whole sequence.
  private var initialSearchQuery: String {
#if os(macOS)
    navigationState.macSearchFieldText
#else
    ""
#endif
  }

  private var homeContent: some View {
    posterShelves(tab: .home, contentType: nil)
  }

  private var catalogContent: some View {
    FilterCatalogTabView(
      catalog: sectionModels.model("catalog") {
        LibraryCatalog(
          itemsService: appContext.contentService,
          authState: authState,
          errorHandler: errorHandler,
          savedFilterKey: "catalog.tab.filter"
        )
      }
    )
  }

  private var collectionsContent: some View {
    RouteStack(tab: .collections, zoom: true) {
      CollectionsView.make(context: appContext,
                           authState: authState,
                           errorHandler: errorHandler)
    }
  }

  private var moviesContent: some View {
    posterShelves(tab: .movies, contentType: .movie)
  }

  private var seriesContent: some View {
    posterShelves(tab: .series, contentType: .serial)
  }

  private var tvContent: some View {
    // Long-lived like Home's catalog: tab switches must not reset the 1 h `/v1/tv` cache.
    TVChannelsView(model: sectionModels.model("tv") {
      TVChannelsModel(contentService: appContext.contentService)
    })
  }

  /// A catalogue kind as its own page. Anime, Documentaries and the rest of kino.pub's
  /// kinds: a hero and shelves, like Series and Movies (Sasha, 2026-12-01). 4K: the
  /// grid a genre opens.
  @ViewBuilder
  private func shelfContent(_ shelf: SidebarShelf) -> some View {
    if let kind = shelf.kind, HomeCatalog.pageKinds.contains(kind) {
      MainStack(tab: .shelf(shelf), catalog: sectionModels.model("shelves-shelf-\(shelf.rawValue)") {
        HomeCatalog(itemsService: appContext.contentService,
                    authState: authState,
                    errorHandler: errorHandler,
                    kind: kind)
      }, settings: shelvesSettings)
      .id(shelf)
    } else {
      gridShelfContent(shelf)
    }
  }

  private func gridShelfContent(_ shelf: SidebarShelf) -> some View {
    RouteStack(tab: .shelf(shelf)) {
      FilteredShelfView.make(filter: shelf.filter,
                             title: shelf.title,
                             context: appContext,
                             authState: authState,
                             errorHandler: errorHandler)
    }
    .id(shelf)
  }

  /// Watch Now / Movies / Series on tvOS — and Watch Now on every platform — share
  /// `MainView` + `HomeCatalog`. Typed catalogs filter Hot / Fresh / Popular to one
  /// `MediaType`; Continue Watching shows on all three, filtered to the tab's kind.
  private func posterShelves(tab: NavigationTabs, contentType: MediaType?) -> some View {
    MainStack(tab: tab, catalog: sectionModels.model("shelves-\(tab)") {
      HomeCatalog(itemsService: appContext.contentService,
                  authState: authState,
                  errorHandler: errorHandler,
                  contentType: contentType)
    }, settings: shelvesSettings)
  }

  /// iPhone and iPad: the hero's gear opens Settings as a sheet, as Library's does. The
  /// iPad has no Settings tab (Sasha, 2026-11-16).
  private var shelvesSettings: AnyView? {
#if os(iOS) || os(visionOS)
    AnyView(settingsContent)
#else
    nil
#endif
  }

  /// macOS and tvOS run the sidebar shell; iOS still gets the shelf-rows Library until
  /// its Podcasts-shaped list lands (`docs/archive/plans/library-sidebar.md`, phase 4).
  @ViewBuilder
  private var libraryContent: some View {
#if os(macOS) || os(tvOS)
    LibraryShellView(
      model: LibraryModel(contentService: appContext.contentService,
                          actionsService: appContext.actionsService,
                          authState: authState,
                          errorHandler: errorHandler),
      catalog: LibrarySectionCatalog(contentService: appContext.contentService,
                                     authState: authState,
                                     errorHandler: errorHandler)
    )
#else
    LibraryView(catalog: PersonalLibraryCatalog(itemsService: appContext.contentService,
                                                authState: authState,
                                                errorHandler: errorHandler),
                bookmarks: LibrarySectionCatalog(contentService: appContext.contentService,
                                                 authState: authState,
                                                 errorHandler: errorHandler),
                settings: AnyView(settingsContent))
#endif
  }

#if !os(macOS)
  private var settingsContent: some View {
    ProfileView(model: ProfileModel(userService: appContext.userService,
                                    errorHandler: errorHandler,
                                    authState: authState))
  }
#endif

#if !os(tvOS)
  /// Mail's «New Folder»: a kino.pub bookmark folder, then selected in the sidebar.
  private func createFolder(named name: String) {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    Task {
      let id: Int
      do {
        id = try await appContext.actionsService.createBookmarkFolder(title: title)
      } catch {
        errorHandler.setError(error)
        return
      }
      // The folder exists from here on: a failed list read must not read as a failed
      // create (Create again would make a second one). The list is marked stale, and the
      // next sidebar sync brings the folder in.
      BookmarkFoldersStore.shared.invalidate()
      sidebarSyncedAt = nil
      do {
        // Asked after the folder exists, not joined to a load already in flight (which
        // would answer without it): the list is then the shared store's too.
        let folders = try await appContext.contentService.fetchBookmarks().items
        BookmarkFoldersStore.shared.adopt(folders)
        sidebarFolders = folders.recentlyUpdatedFirst()
        sidebarSyncedAt = Date()
        navigationState.selectBrowseTab(.bookmark(id))
      } catch {
        errorHandler.setError(error)
      }
    }
  }
#endif

  // MARK: - Badge data

  /// Only the badge counts are fetched here. The profile avatar deliberately is **not**:
  /// `SettingsRootView` already loads and caches it for the one screen that draws it,
  /// and this view's copy fed a `@State` no branch of the body ever rendered — a network
  /// fetch per sign-in for nothing. Left over from the parked sidebar shell.
  private func loadSidebarChrome() async {
    let epoch = sessionEpoch
    async let foldersTask = fetchFolders()
    async let watchlistTask = refreshFollowedList()
    let folders = await foldersTask
    let serials = await watchlistTask
    // Signed out while the lists were out: they are the old account's.
    guard authState.phase == .signedIn, sessionEpoch == epoch else { return }
    sidebarFolders = folders
    AppIconBadgeController.apply(serials: serials)
    sidebarSyncedAt = Date()
    await LocalBookmarkPromotion.run()
  }

  private func syncSidebarFolders() async {
    if let sidebarSyncedAt, Date().timeIntervalSince(sidebarSyncedAt) < Self.sidebarSyncTTL { return }
    let epoch = sessionEpoch
    async let foldersTask = fetchFolders()
    async let watchlistTask = refreshFollowedList()
    let folders = await foldersTask
    let serials = await watchlistTask
    guard authState.phase == .signedIn, sessionEpoch == epoch else { return }
    if folders != sidebarFolders { sidebarFolders = folders }
    AppIconBadgeController.apply(serials: serials)
    sidebarSyncedAt = Date()
    await LocalBookmarkPromotion.run()
  }

  /// Every folder, empty ones too: a folder is a place the viewer made, as Mail's and
  /// Music's are — and one just made with «New Folder» has nothing in it yet.
  private func fetchFolders() async -> [Bookmark] {
    await BookmarkFoldersStore.shared.refreshIfStale(using: appContext.contentService)
      .recentlyUpdatedFirst()
  }

  /// The badge reads `WatchingListCache.followedEpisodeTotal`; this only makes sure the
  /// followed list is there (a warm cache answers without a request). Errors keep the
  /// last number. Also returns the serials so the Home Screen badge can count
  /// shows-with-new when that mode is on.
  private func refreshFollowedList() async -> [WatchingItem] {
    do {
      return try await WatchingListCache.shared.serials(subscribedOnly: true,
                                                       using: appContext.contentService)
    } catch {
      return []
    }
  }
}

/*
 PARKED — sidebarAdaptable / locked-sidebar experiments (revisit with docs + device checks)

 Do not re-enable until sidebar toggle / hide / edit are solved the system way:
 - TabView(.sidebarAdaptable) + TabSection + tabViewSidebarBottomBar / Header
 - TabViewCustomization (macOS hide/reorder) — intentionally omitted before; still open
 - .toolbar(removing: .sidebarToggle) + CommandGroup(replacing: .sidebar)
 - NavigationSplitView + List(selection:) / custom Button rows — rejected vs apple-native-design
 - Home segmented For You/Movies/Series instead of separate tabs

 Working prototypes: Views/UILab/UILabRoot.swift (adaptable vs split).
*/

/// Dedicated Catalog tab (`NavigationTabs.catalog`) separated from Search for genre,
/// type, country, year, rating, and sort browsing without the search keyboard.
struct FilterCatalogTabView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL

  @StateObject private var catalog: LibraryCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
#if !os(tvOS)
  @State private var showingFilters = false
#endif

  init(catalog: @autoclosure @escaping () -> LibraryCatalog) {
    _catalog = StateObject(wrappedValue: catalog())
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    RouteStack(tab: .catalog, zoom: true) {
      content
        .platformNavigationTitle("Catalog")
#if !os(tvOS)
#if !os(visionOS)
        .navigationSubtitle(LibraryBrowserSubtitle.text(for: catalog))
#endif
        .toolbar {
          LibraryFiltersToolbar(catalog: catalog, showingFilters: $showingFilters)
        }
        .catalogGridChrome()
        .sheet(isPresented: $showingFilters) {
          LibraryFilterSheet(catalog: catalog)
#if os(macOS)
            .frame(minWidth: 420, minHeight: 560)
#endif
        }
#endif
#if os(macOS)
        .macToolbarSearch()
#endif
        .handleError(state: $errorHandler.state)
        .task {
          cardMenu.bind(errorHandler: errorHandler)
          if let pending = navigationState.pendingCatalogFilter {
            navigationState.pendingCatalogFilter = nil
            catalog.applyExternalFilter(pending)
          } else if catalog.items.isEmpty {
            await catalog.load()
          } else {
            await catalog.revalidate(force: false)
          }
        }
        .task { await cardMenu.refreshFolders() }
        .mediaCardNewFolderAlert(cardMenu)
        .onChange(of: navigationState.pendingCatalogFilter) { _, pending in
          guard let pending else { return }
          navigationState.pendingCatalogFilter = nil
          catalog.applyExternalFilter(pending)
        }
    }
  }

  @ViewBuilder
  private var content: some View {
#if os(tvOS)
    TVPage(
      sections: tvSections,
      status: tvStatus,
      accessibilityID: "piratic.page.catalog",
      onSelect: { _, item in
        switch item {
        case .card(let card):
          navigationState.push(.detailsById(card.itemID))
        case .chip(let chip) where chip.id == TVSearchFilters.clear:
          catalog.clearFilters()
        default:
          break
        }
      },
      onChipOption: { chip, option in
        TVSearchFilters.apply(chip: chip, option: option, to: catalog)
      },
      onChipSelection: { chip, selection in
        TVSearchFilters.applySelection(chip: chip, selection: selection, to: catalog)
      },
      onNearEnd: { section in
        guard section.id == "browse", let last = catalog.items.last else { return }
        catalog.loadMoreContent(after: last)
      },
      contextMenuProvider: { card in
        MediaCardContextMenus.entries(for: card,
                                      surface: .shelf,
                                      menu: cardMenu,
                                      pushRoute: { navigationState.push($0) },
                                      openURL: { openURL($0) })
      },
      onRetry: { Task { await catalog.refresh() } },
      returnsToTopOnMenu: true
    )
    .ignoresSafeArea()
#else
    if catalog.loadFailed && catalog.items.isEmpty {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: {
        Task { await catalog.refresh() }
      })
    } else {
      ContentItemsListView(
        items: $catalog.items,
        onLoadMoreContent: { item in
          catalog.loadMoreContent(after: item)
        },
        navigationLinkProvider: { item in
          CatalogRoutesLinkProvider().link(for: item)
        },
        contextMenuProvider: { item in
          MediaCardContextMenus.entries(
            for: item,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) }
          )
        },
        placeholderCount: (catalog.items.isEmpty && catalog.isLoading) ? 12 : 0,
        emptyMessage: (catalog.items.isEmpty && !catalog.isLoading) ? "No Results" : nil,
        // Podcasts' «No Episodes · Clear All Filters».
        emptyAction: catalog.filter.hasActiveFilters
          ? (title: "Clear All Filters", action: { catalog.clearFilters() }) : nil,
        pagination: catalog.paginationState,
        onRetryPagination: {
          catalog.retryPagination()
        }
      )
      .environment(\.catalogCaptionOmittedGenreIDs, catalog.filter.captionOmittedGenreIDs)
    }
#endif
  }

#if os(tvOS)
  private var tvSections: [TVPageSection] {
    let filters = TVSearchFilters.row(catalog: catalog, searching: false)
    let cards = catalog.items.map { MediaCard($0) }
    if cards.isEmpty {
      return catalog.isLoading
        ? [filters, .placeholder(id: "browse", title: nil, kind: .poster, columns: 6, flow: .grid)]
        : [filters]
    }
    return [
      filters,
      .posters(id: "browse", title: nil, flow: .grid, caption: .always,
               loadsMore: catalog.hasMorePages,
               omittedCaptionGenreIDs: catalog.filter.captionOmittedGenreIDs, cards: cards)
    ]
  }

  private var tvStatus: TVPageStatus {
    let empty = catalog.items.isEmpty
    if catalog.loadFailed && empty {
      return .failed(message: catalog.loadError?.userFacingMessage
                       ?? "Check your connection and try again.".localized,
                     retryTitle: "Try Again".localized)
    }
    if empty && !catalog.isLoading, catalog.filter.hasActiveFilters {
      return .message("Nothing Matches These Filters".localized)
    }
    return .content
  }
#endif
}

struct TabsNavigationView_Previews: PreviewProvider {
  static var previews: some View {
    TabsNavigationView()
      .environmentObject(NetworkMonitor())
  }
}

#if os(macOS)
/// The account at the foot of the sidebar, as the TV app has it: the avatar and the name.
/// A click opens the Settings window.
private struct MacSidebarAccount: View {
  let userService: UserService
  @EnvironmentObject private var authState: AuthState
  @Environment(\.openWindow) private var openWindow
  @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 28
  @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 60

  private var user: UserData? { UserProfileStore.shared.user }
  private var name: String? {
    user.map { $0.profile.name.flatMap { $0.isEmpty ? nil : $0 } ?? $0.username }
  }
  private var avatarURL: URL? { user?.profile.avatarURL }
  /// No source connected: the foot offers «Войти…» instead of a stale account name.
  private var isSignedIn: Bool { authState.userState == .authorized }

  var body: some View {
    // The TV app's: a 60 pt row under a hairline, a 28 pt avatar, the name in the
    // sidebar rows' own type (measured, 2026-10-30).
    VStack(spacing: 0) {
      Divider()
      Button {
        if isSignedIn {
          openWindow(id: SettingsWindow.id)
        } else {
          SourceConnection.shared.connect()
        }
      } label: {
        HStack(spacing: 10) {
          CachedRemoteImage(url: isSignedIn ? avatarURL : nil, contentMode: .fill,
                            placeholder: { Image(systemName: "person.crop.circle.fill").resizable() },
                            failure: { Image(systemName: "person.crop.circle.fill").resizable() })
            .foregroundStyle(.secondary)
            .frame(width: avatarSize, height: avatarSize)
            .clipShape(Circle())
          Text(isSignedIn ? (name ?? "") : "Sign In…".localized)
            .font(.body)
            .lineLimit(1)
          Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(.horizontal, 18)
      .frame(height: rowHeight)
    }
    .task {
      // The shared profile: the cached copy at once, `/v1/user` only when it is stale.
      // Runs once, for a session already signed in at launch. A sign-in later is
      // reconciled by AuthState itself (it saves the new account's profile and username),
      // so the foot only reads `UserProfileStore` and never writes identity on that turn.
      guard isSignedIn, let user = await UserProfileStore.shared.refreshIfStale(using: userService) else { return }
      authState.rememberSignedInUsername(user.username)
    }
  }
}

#endif

#if os(macOS)
/// The search field at the sidebar's top, unless the legacy chrome is on.
private struct MacSidebarSearchIfOn: ViewModifier {
  func body(content: Content) -> some View {
    if FeatureFlags.macLegacySearchChrome {
      content
    } else {
      content.macSidebarSearch()
    }
  }
}

/// A strip as tall as the window toolbar that moves the window, the way the titlebar
/// does over a page that scrolls under it.
private struct MacToolbarDragStrip: View {
  @State private var height: CGFloat = 0

  var body: some View {
    Color.clear
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .contentShape(Rectangle())
      .gesture(WindowDragGesture())
      .allowsWindowActivationEvents(true)
      .accessibilityHidden(true)
      .ignoresSafeArea(edges: .top)
      .background {
        // The toolbar's height: the top safe area this column has.
        Color.clear.onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: {
          height = $0
        }
      }
  }
}
#endif

extension GenreKind {
  /// The set's heading in genre lists, as the sidebar heads its sections.
  var title: String {
    switch self {
    case .movie: "Movies & Series".localized
    case .docu: "Documentary".localized
    case .tvshow: "Kind_tvShows".localized
    case .music: "GenreKind_Music".localized
    }
  }
}

/// A genre as a list of genres names it: the plural, as Music's Genres and the TV app
/// title their rows — «Боевики», «Комедии», «Исторические» — not the card's «Боевик»
/// (Sasha, 2026-12-06: «локализовать… без больших букв и чтобы были множественные
/// числа»). The plurals are `Genre_<kino.pub id>` in Localizable, the same words the
/// filter chips use; a genre with none keeps its own name (Космос, Джаз).
enum GenrePluralName {
  static func title(kinopubID: Int, fallback: String) -> String {
    let key = "Genre_\(kinopubID)"
    let plural = key.localized
    return plural == key ? fallback : plural
  }

  static func title(of genre: MediaGenre) -> String {
    title(kinopubID: genre.id, fallback: genre.title)
  }

  /// One of our genres (a TMDB one, say) by the plural of its first kino.pub id.
  static func title(of genre: Genre, languageCode: String) -> String {
    let name = genre.name.value(languageCode: languageCode)
    guard let id = GenreVocabulary.kinopubIDs(ofGenre: genre.id).first else { return name }
    return title(kinopubID: id, fallback: name)
  }

  /// TMDB's folded pairs as one row: «Боевики и приключения», «Action & Adventure» — the
  /// second word in lower case in Russian, where only a sentence's first word is capital.
  static func title(of genres: [Genre], languageCode: String) -> String {
    let names = genres.map { title(of: $0, languageCode: languageCode) }
    guard languageCode.hasPrefix("ru") else { return names.joined(separator: " & ") }
    return names.enumerated()
      .map { $0.offset == 0 ? $0.element : $0.element.lowercased(with: Locale(identifier: "ru")) }
      .joined(separator: " и ")
  }
}

#if !os(tvOS)
/// A list of the page's own beside its content — Genres, a title's Cast & Crew. Opens as
/// wide as the window's sidebar; the reader widens it by its edge, as Music's and Notes'
/// columns, and the width is kept for every such column.
enum InnerSidebar {
  static let width: CGFloat = 220
  static let widthRange: ClosedRange<Double> = 180...420
  static let storageKey = "innerSidebarWidth"
}

/// A page with a list column of its own beside the window's sidebar, as Music's Artists
/// and Notes' list: the column, a hairline from the window's top edge to its bottom —
/// through the toolbar, so the column reads as a column of the window — and the page.
/// One component for Genres, the TMDB lists and the cast (Sasha, 2026-12-06: «в жанрах не
/// такой сайдбар как у актеров, не отделен»). The hairline is the column's resize edge:
/// the pointer turns into the column-resize arrows over it and a drag widens the column
/// (Sasha, 2026-12-06: «надо сделать расширяющейся… не видно даже названия некоторые»).
struct InnerSidebarSplit<Column: View, Detail: View>: View {
  @ViewBuilder var column: () -> Column
  @ViewBuilder var detail: () -> Detail

  @AppStorage(InnerSidebar.storageKey) private var storedWidth = Double(InnerSidebar.width)
  /// How far a drag under way has moved the edge. The width goes to the defaults once,
  /// when the drag ends, not on every frame; the system zeroes this when a drag ends or is
  /// cancelled, so an interrupted drag leaves no stale width.
  @GestureState private var dragTranslation: Double = 0

  private var width: CGFloat { clamped(Double(clamped(storedWidth)) + dragTranslation) }

  var body: some View {
    HStack(spacing: 0) {
      column()
        .frame(width: width)
      Divider()
        .ignoresSafeArea(edges: .vertical)
        .overlay { resizeHandle }
      detail()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func clamped(_ width: Double) -> CGFloat {
    CGFloat(min(max(width, InnerSidebar.widthRange.lowerBound), InnerSidebar.widthRange.upperBound))
  }

  /// A strip a few points wide over the hairline, the way AppKit's split views take the
  /// pointer beside their thin divider.
  private var resizeHandle: some View {
    Color.clear
      .frame(width: 8)
      .contentShape(Rectangle())
#if os(macOS)
      .pointerStyle(.columnResize)
#endif
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .updating($dragTranslation) { value, translation, _ in
            translation = Double(value.translation.width)
          }
          .onEnded { value in
            storedWidth = Double(clamped(Double(clamped(storedWidth)) + Double(value.translation.width)))
          }
      )
      // Double-click the edge: back to the width it opened at, as Finder's columns.
      .onTapGesture(count: 2) { storedWidth = Double(InnerSidebar.width) }
      .ignoresSafeArea(edges: .vertical)
  }
}

/// Genres as the TV app has them. Mac: the list in a column of its own beside the
/// sidebar, the selected genre's titles beside it. iPad: the list, each genre pushing its
/// titles.
private struct MacGenresView: View {
  @Environment(\.appContext) private var appContext
  @EnvironmentObject private var authState: AuthState
  @Environment(ErrorHandler.self) private var errorHandler
  /// kino.pub's genre sets, each under its heading: films and series, documentaries,
  /// TV shows, music — not one alphabet of Боевик, Флот and Хаус (Sasha, 2026-12-02).
  @State private var sections: [GenreSection] = []
  @AppStorage("genreSelection") private var selection: Int?

  private struct GenreSection: Identifiable {
    let kind: GenreKind
    let genres: [MediaGenre]
    var id: GenreKind { kind }
  }

  private var genres: [MediaGenre] { sections.flatMap(\.genres) }
#if os(macOS)
  @FocusState private var gridFocused: Bool
#endif

  var body: some View {
#if os(iOS) || os(visionOS)
    RouteStack(tab: .genres) {
      List(sections) { section in
        Section(section.kind.title) {
          ForEach(section.genres) { genre in
            NavigationLink(value: Route.filteredShelf(filter(for: genre), title: GenrePluralName.title(of: genre))) {
              Label(GenrePluralName.title(of: genre), systemImage: MacGenreSymbol.name(for: genre))
            }
          }
        }
      }
      .platformNavigationTitle("SidebarGenres".localized)
    }
    .task { await loadGenres() }
#else
    InnerSidebarSplit {
      ScrollViewReader { proxy in
        List(selection: $selection) {
          ForEach(sections) { section in
            Section(section.kind.title) {
              ForEach(section.genres) { genre in
                Label(GenrePluralName.title(of: genre), systemImage: MacGenreSymbol.name(for: genre))
                  .tag(Optional(genre.id))
                  .id(genre.id)
              }
            }
          }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        // The remembered genre is in view when the list opens, as Finder and Mail
        // reveal their selection; a click later does not move the list.
        .onChange(of: sections.isEmpty, initial: true) { _, empty in
          guard !empty, let selection else { return }
          proxy.scrollTo(selection, anchor: .center)
        }
      }
    } detail: {
      RouteStack(tab: .genres) {
        if let selection, let genre = genres.first(where: { $0.id == selection }) {
          FilteredShelfView.make(filter: filter(for: genre),
                                 title: GenrePluralName.title(of: genre),
                                 context: appContext,
                                 authState: authState,
                                 errorHandler: errorHandler)
            .id(genre.id)
        } else {
          Color.clear
        }
      }
      // Focus goes to the titles after a pick, as the sidebar hands it to the page: the
      // pick then stays grey under bold type, not the blue of a focused list.
      .focusable(interactions: .edit)
      .focusEffectDisabled()
      .focused($gridFocused)
      .environment(\.pageHoldsKeyboardFocus, gridFocused)
    }
    .onChange(of: selection) { gridFocused = true }
    .task { await loadGenres() }
#endif
  }

  /// One kino.pub id per row: a genre in two sets is a row in each — «Исторический» is
  /// 18 among films and 51 among documentaries — so a section shows its own kind of titles.
  private func filter(for genre: MediaGenre) -> LibraryFilter {
    LibraryFilter(genreID: genre.id)
  }

  private func loadGenres() async {
    guard sections.isEmpty, let all = try? await appContext.contentService.fetchGenres(for: nil).items
    else { return }
    // kino.pub's sets in their order (GenreKind); a set it does not name joins the films.
    sections = GenreKind.allCases.compactMap { kind in
      // One row per genre of ours within a set.
      var seen = Set<String>()
      let rows = all.filter { ($0.kind ?? .movie) == kind }
        .filter { seen.insert($0.genreID ?? $0.title.lowercased()).inserted }
        .sorted {
          GenrePluralName.title(of: $0).localizedCaseInsensitiveCompare(GenrePluralName.title(of: $1))
            == .orderedAscending
        }
      return rows.isEmpty ? nil : GenreSection(kind: kind, genres: rows)
    }
    // A remembered genre that is gone falls back to the first.
    if selection == nil || !genres.contains(where: { $0.id == selection }) {
      selection = genres.first?.id
    }
  }
}

/// A page of named TMDB lists without kino.pub, grouped under headings, as the Genres page
/// is: Mac a list column beside the selected list's titles, iPad a list pushing each one.
/// Genres and «Подборки» both (Sasha, 2026-12-04: «как у жанров»).
private struct GuestSectionsView: View {
  struct Row: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String?
    let symbol: String
    let path: String
  }

  struct Section: Identifiable {
    let title: String
    let rows: [Row]
    var id: String { title }
  }

  let tab: NavigationTabs
  let title: String
  let sections: [Section]
  @AppStorage private var selection: String?
#if os(macOS)
  @FocusState private var gridFocused: Bool
#endif

  init(tab: NavigationTabs, title: String, selectionKey: String, sections: [Section]) {
    self.tab = tab
    self.title = title
    self.sections = sections
    _selection = AppStorage(selectionKey)
  }

  private var rows: [Row] { sections.flatMap(\.rows) }

  @ViewBuilder
  private func label(_ row: Row) -> some View {
    if let subtitle = row.subtitle {
      Label {
        Text(row.title)
        Text(subtitle)
      } icon: {
        Image(systemName: row.symbol)
      }
    } else {
      Label(row.title, systemImage: row.symbol)
    }
  }

  var body: some View {
#if os(iOS) || os(visionOS)
    RouteStack(tab: tab) {
      List(sections) { section in
        SwiftUI.Section(section.title) {
          ForEach(section.rows) { row in
            NavigationLink(value: Route.tmdbList(path: row.path, title: row.title, coming: false)) {
              label(row)
            }
          }
        }
      }
      .platformNavigationTitle(title)
    }
#else
    InnerSidebarSplit {
      ScrollViewReader { proxy in
        List(selection: $selection) {
          ForEach(sections) { section in
            SwiftUI.Section(section.title) {
              ForEach(section.rows) { row in
                label(row).tag(Optional(row.id)).id(row.id)
              }
            }
          }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        // The remembered row is in view when the list opens, as on Genres: a series genre
        // at the bottom of the list was selected but out of sight.
        .onAppear {
          guard let selection else { return }
          proxy.scrollTo(selection, anchor: .center)
        }
      }
    } detail: {
      RouteStack(tab: tab) {
        if let row = rows.first(where: { $0.id == selection }) ?? rows.first {
          GuestListView(path: row.path, title: row.title, coming: false)
            .id(row.id)
        } else {
          Color.clear
        }
      }
      .focusable(interactions: .edit)
      .focusEffectDisabled()
      .focused($gridFocused)
      .environment(\.pageHoldsKeyboardFocus, gridFocused)
    }
    .onChange(of: selection) { gridFocused = true }
    // The page shows the first list when nothing is remembered: the list says so, as
    // Music's Artists opens with its first row selected (Sasha, 2026-12-06: «не выбрано в
    // меню при открытии»).
    .onAppear {
      if !rows.contains(where: { $0.id == selection }) { selection = rows.first?.id }
    }
#endif
  }
}

/// Genres without kino.pub: TMDB's film and series genres, named and drawn as ours
/// (genres.json), each opening TMDB's titles of that genre, the most popular first (Sasha,
/// 2026-12-04: «никогда не поверю что не можем повторить разделы кинопаба без него»).
private enum GuestGenres {
  /// TMDB's `/genre/movie/list` and `/genre/tv/list`, less TV Movie, News and Soap (no
  /// kino.pub section), and what a sidebar place already is (Аниме, Мультфильмы,
  /// Документальное, ТВ-шоу have their own pages).
  private static let movieGenres = [28, 12, 35, 80, 18, 10751, 14, 36, 27, 10402, 9648, 10749, 878, 53, 10752, 37]
  private static let tvGenres = [10759, 35, 80, 18, 10751, 10762, 9648, 10765, 10768, 37]

  static let sections: [GuestSectionsView.Section] = [
    .init(title: "Movies".localized, rows: sorted(movieGenres.map { row(tmdb: $0, type: "movie") })),
    .init(title: "Series".localized, rows: sorted(tvGenres.map { row(tmdb: $0, type: "tv") })),
  ]

  private static func sorted(_ rows: [GuestSectionsView.Row]) -> [GuestSectionsView.Row] {
    rows.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
  }

  private static func row(tmdb id: Int, type: String) -> GuestSectionsView.Row {
    let genres = GenreVocabulary.tmdb(id: id, name: nil)
    // TMDB's TV list folds two into one id: both names, «Боевики и приключения».
    let title = GenrePluralName.title(of: genres, languageCode: MediaLanguage.current.rawValue)
    return .init(id: "\(type)-\(id)", title: title, subtitle: nil,
                 symbol: MacGenreSymbol.name(genreID: genres.first?.id, title: title),
                 path: "discover/\(type)?with_genres=\(id)&sort_by=popularity.desc&vote_count.gte=20")
  }
}

private struct GuestGenresView: View {
  var body: some View {
    GuestSectionsView(tab: .genres, title: "SidebarGenres".localized,
                      selectionKey: "guestGenreSelection", sections: GuestGenres.sections)
  }
}

/// The worker's lists for «Подборки», loaded once and shared by the page and the Mac
/// sidebar's subcategory rows under it.
@MainActor
final class GuestCollectionsStore: ObservableObject {
  static let shared = GuestCollectionsStore()

  @Published private(set) var sources: [GuestCollectionsView.Source] = []
  @Published private(set) var failed = false
  private var loading = false

  func loadIfNeeded() async {
    guard sources.isEmpty, !loading else { return }
    await load()
  }

  func load() async {
    loading = true
    defer { loading = false }
    failed = false
    guard let found = await AppContext.shared.metadataService.catalogTitles?.listSections(), !found.isEmpty else {
      failed = true
      return
    }
    sources = GuestCollectionsView.makeSources(from: found)
  }
}

/// «Подборки» from the worker's lists, source › subcategory as kino.pub's page had them
/// (Sasha, 2026-12-05: «TMDB > Франшизы / Списки, Кинопаб > Коллекции / Категории… субкатегории
/// как раньше»). Mac: the subcategories are rows under «Подборки» in the window's own sidebar
/// («давай в подборках тогда сделаем это стрелкой»), the page shows the chosen one's lists as
/// collection cards, or every subcategory under its heading for «Подборки» itself; iPad: a
/// list, each subcategory pushing its cards. Data: the worker's `/v1/lists`, kino.pub's
/// categories from the kpapp snapshot (`CollectionCategory`).
struct GuestCollectionsView: View {
  struct Group: Identifiable {
    let title: String?
    let lists: [CatalogTitlesClient.ListEntry]
    var id: String { title ?? "" }
  }

  /// A subcategory's name and glyph, known before its lists arrive, so the sidebar rows are
  /// there from the first frame.
  struct SubcategoryInfo: Identifiable, Hashable {
    let id: String
    let source: String
    let titleKey: String
    let symbol: String
    /// kino.pub's own lists: its page is «Подборки» itself while kino.pub is connected.
    var isKinoPub: Bool { id.hasPrefix("kinopub-") }
    var title: String { titleKey.localized }
    var sidebarTitle: String { source + " › " + title }

    static let all: [SubcategoryInfo] = [
      SubcategoryInfo(id: "tmdb-franchises", source: "TMDB", titleKey: "Collections_Franchises", symbol: "film.stack"),
      SubcategoryInfo(id: "trakt-popular", source: "Trakt", titleKey: "Collections_Popular", symbol: "star"),
      SubcategoryInfo(id: "trakt-trending", source: "Trakt", titleKey: "Collections_Trending", symbol: "flame"),
      SubcategoryInfo(id: "kinopub-popular", source: "Collection_SourceName".localized, titleKey: "Collections_Popular", symbol: "star"),
      SubcategoryInfo(id: "kinopub-categories", source: "Collection_SourceName".localized, titleKey: "Collections_Categories",
                      symbol: "square.grid.2x2"),
    ]

    static func find(_ id: String) -> SubcategoryInfo? { all.first { $0.id == id } }
  }

  struct Subcategory: Identifiable {
    let info: SubcategoryInfo
    let groups: [Group]
    /// The same lists a section per category (kino.pub's popular), behind the View menu's
    /// «По категориям» toggle; nil: the subcategory has no such grouping.
    let categorized: [Group]?
    var id: String { info.id }
    var title: String { info.title }
    var symbol: String { info.symbol }
    var count: Int { groups.reduce(0) { $0 + $1.lists.count } }

    init(_ id: String, groups: [Group], categorized: [Group]? = nil) {
      info = SubcategoryInfo.find(id)!
      self.groups = groups
      self.categorized = categorized
    }
  }

  struct Source: Identifiable {
    let title: String
    let subcategories: [Subcategory]
    var id: String { title }
  }

  /// The Mac sidebar's rows under «Подборки»: kino.pub's own are the page itself while it is
  /// connected; once the lists are in, a subcategory with none is left out.
  static func sidebarEntries(withKinoPub: Bool, loaded: [Source]) -> [SubcategoryInfo] {
    let present = Set(loaded.flatMap(\.subcategories).map(\.id))
    return SubcategoryInfo.all.filter { info in
      !(withKinoPub && info.isKinoPub) && (loaded.isEmpty || present.contains(info.id))
    }
  }

  /// nil: «Подборки» itself, every subcategory under its heading (Mac).
  var subcategory: String? = nil

  @ObservedObject private var store = GuestCollectionsStore.shared

  private var subcategories: [Subcategory] { store.sources.flatMap(\.subcategories) }

  var body: some View {
    SwiftUI.Group {
      if !store.sources.isEmpty {
        content
      } else if store.failed {
        UnavailableView(title: "Couldn't Load", systemImage: "wifi.exclamationmark",
                        message: "Check your connection and try again.".localized,
                        retryTitle: "Try Again", onRetry: { Task { await store.load() } })
      } else {
        LoadingIndicatorView()
      }
    }
    .task { await store.loadIfNeeded() }
  }

  @ViewBuilder
  private var content: some View {
#if os(macOS)
    let selected = subcategory.flatMap { id in subcategories.first { $0.id == id } }
    RouteStack(tab: .collections) {
      if let selected {
        GuestListGrid(groups: selected.groups, categorized: selected.categorized)
          .platformNavigationTitle(selected.info.sidebarTitle)
          .id(selected.id)
      } else {
        GuestListGrid(groups: overviewGroups(categorized: false), categorized: overviewCategorized)
          .platformNavigationTitle("Bundles".localized)
          .id("all")
      }
    }
#else
    RouteStack(tab: .collections) {
      List(store.sources) { source in
        Section(source.title) {
          ForEach(source.subcategories) { sub in
            NavigationLink {
              GuestListGrid(groups: sub.groups, categorized: sub.categorized).platformNavigationTitle(sub.title)
            } label: {
              Label(sub.title, systemImage: sub.symbol).badge(sub.count)
            }
          }
        }
      }
      .platformNavigationTitle("Bundles".localized)
    }
#endif
  }

  /// The overview with «По категориям» on: kino.pub's popular lists in their categories, in
  /// place of the one long run (and of the whole-snapshot categories, which would repeat the
  /// headings). nil while no subcategory has a grouping.
  private var overviewCategorized: [Group]? {
    subcategories.contains { $0.categorized != nil } ? overviewGroups(categorized: true) : nil
  }

  /// Every subcategory's lists under its own heading (kino.pub's categories under theirs).
  private func overviewGroups(categorized: Bool) -> [Group] {
    let replaced = categorized && subcategories.contains { $0.categorized != nil }
    return subcategories.flatMap { sub -> [Group] in
      if replaced {
        if let groups = sub.categorized { return groups }
        if sub.id == "kinopub-categories" { return [] }
      }
      if sub.groups.count == 1, sub.groups[0].title == nil {
        return [Group(title: sub.info.sidebarTitle, lists: sub.groups[0].lists)]
      }
      return sub.groups
    }
  }

  static func makeSources(from sections: [CatalogTitlesClient.ListSection]) -> [Source] {
    func lists(_ id: String) -> [CatalogTitlesClient.ListEntry] { sections.first { $0.id == id }?.lists ?? [] }
    var out: [Source] = []
    let franchises = lists("franchises")
    if !franchises.isEmpty {
      out.append(Source(title: "TMDB", subcategories: [
        Subcategory("tmdb-franchises", groups: [Group(title: nil, lists: franchises)]),
      ]))
    }
    let trakt = lists("trakt")
    if !trakt.isEmpty {
      let popular = trakt.filter { $0.group != "trending" }
      let trending = trakt.filter { $0.group == "trending" }
      out.append(Source(title: "Trakt", subcategories: [
        Subcategory("trakt-popular", groups: [Group(title: nil, lists: popular)]),
        Subcategory("trakt-trending", groups: [Group(title: nil, lists: trending)]),
      ].filter { $0.count > 0 }))
    }
    // kino.pub's lists come through the worker's own session: none while it has none.
    // The worker copies kino.pub's raw names; Sasha's own (the snapshot's) win, as on the
    // signed-in page (2026-12-06: «лейблы тут не такие как локально я писал»).
    let kinopub = lists("kinopub").map(kinoPubNamed)
    if !kinopub.isEmpty {
      let categories = kinoPubCategorized(kinopub)
      out.append(Source(title: "Collection_SourceName".localized, subcategories: [
        // «По категориям» shows every collection kpapp files (531), not only the worker's
        // popular 50: those alone left most headings with one card (2026-12-06).
        Subcategory("kinopub-popular", groups: [Group(title: nil, lists: kinopub)],
                    categorized: categories),
        Subcategory("kinopub-categories", groups: categories),
      ].filter { $0.count > 0 }))
    }
    return out
  }

  /// A kino.pub list from the worker under the name the app shows for that collection.
  private static func kinoPubNamed(_ list: CatalogTitlesClient.ListEntry) -> CatalogTitlesClient.ListEntry {
    guard list.id.hasPrefix("kinopub/"), let id = Int(list.id.dropFirst("kinopub/".count)) else { return list }
    let title = CollectionCategory.displayTitle(forCollectionID: id, serverTitle: list.title)
    guard title != list.title else { return list }
    return CatalogTitlesClient.ListEntry(id: list.id, title: title, subtitle: list.subtitle, count: list.count,
                                         poster: list.poster, path: list.path, group: list.group,
                                         watchers: list.watchers, views: list.views)
  }

  /// Every kpapp category with all its collections, as the signed-in page's «По категориям»
  /// (`CollectionsModel.categorySections`): kpapp's order, the worker's entry (counts) where
  /// it has the list, and a popular list the snapshot doesn't know goes to the last
  /// category, «Другие».
  private static func kinoPubCategorized(_ lists: [CatalogTitlesClient.ListEntry]) -> [Group] {
    let known = Dictionary(lists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let uncategorised = lists.filter { list in
      Int(list.id.dropFirst("kinopub/".count)).flatMap { CollectionCategory.containing(collectionID: $0) } == nil
    }
    let lastID = CollectionCategory.catalog.last?.id
    return CollectionCategory.catalog.compactMap { category in
      var members = category.collections.map { entry in
        known["kinopub/\(entry.id)"]
          ?? CatalogTitlesClient.ListEntry(id: "kinopub/\(entry.id)", title: entry.title,
                                           path: "v1/lists/kinopub/\(entry.id)")
      }
      if category.id == lastID { members += uncategorised }
      return members.isEmpty ? nil : Group(title: category.title, lists: members)
    }
  }
}

#if os(macOS)
/// The rows under «Подборки» in the Mac sidebar. A view of its own so the lists arriving
/// redraw these rows, not the whole window's shell.
struct GuestCollectionsSidebarRows: View {
  let withKinoPub: Bool
  let reselect: (NavigationTabs) -> Void
  @ObservedObject private var store = GuestCollectionsStore.shared

  var body: some View {
    ForEach(GuestCollectionsView.sidebarEntries(withKinoPub: withKinoPub, loaded: store.sources)) { entry in
      Label(entry.sidebarTitle, systemImage: entry.symbol)
        .tag(NavigationTabs.collectionsGroup(entry.id))
        .sidebarReselect(.collectionsGroup(entry.id), using: reselect)
    }
    .task { await store.loadIfNeeded() }
  }
}
#endif

/// How the guest «Подборки» order a subcategory's lists (the View menu's Sort submenu).
/// Popularity is the source's own order (TMDB, Trakt, kino.pub views).
enum GuestListsSort: String, CaseIterable, Hashable {
  case popularity
  case title
  case count

  static let storageKey = "guestCollections.sort"
  static let descendingKey = "guestCollections.sortDescending"

  var titleKey: String {
    switch self {
    case .popularity: return "Sort_Popularity"
    case .title: return "Sort_Title"
    case .count: return "Sort_ItemCount"
    }
  }
  var descendingTitleKey: String { self == .title ? "Sort_ZtoA" : "Sort_HighToLow" }
  var ascendingTitleKey: String { self == .title ? "Sort_AtoZ" : "Sort_LowToHigh" }
  var prefersDescending: Bool { self != .title }
}

extension CatalogTitlesClient.ListEntry {
  /// The list's own page on its site, where it has one: a TMDB collection, a Trakt list.
  var webURL: URL? {
    let parts = path.split(separator: "/")
    guard parts.count == 4, parts[0] == "v1", parts[1] == "lists" else { return nil }
    switch parts[2] {
    case "collection": return URL(string: "https://www.themoviedb.org/collection/\(parts[3])")
    case "trakt": return URL(string: "https://trakt.tv/lists/\(parts[3])")
    default: return nil
    }
  }

  var route: Route { Route.tmdbList(path: path, title: title, coming: false) }
}

/// A subcategory's lists in the look the kino.pub «Подборки» page offers (`CollectionsLayout`:
/// fanned cards, shelves or rows), under the group's heading where it has one (kino.pub's
/// categories), with the same View menu: look, then Sort. A list's covers are asked for only
/// when it comes into view; nothing else loads until a list is opened.
private struct GuestListGrid: View {
  private let ungrouped: [GuestCollectionsView.Group]
  private let categorized: [GuestCollectionsView.Group]?

  init(groups: [GuestCollectionsView.Group], categorized: [GuestCollectionsView.Group]? = nil) {
    ungrouped = groups
    self.categorized = categorized
  }

  /// The signed-in page's «По категориям» toggle, the same setting.
  @AppStorage(CollectionsGrouping.storageKey) private var groupsByCategory = false
  private var groups: [GuestCollectionsView.Group] {
    groupsByCategory ? (categorized ?? ungrouped) : ungrouped
  }

  @AppStorage("guestCollections.layout") private var storedLayout = CollectionsLayout.cards
  /// Temporary perf A/B: `-PIRATICPerfFlags aslist` measures the plain rows.
  private var layout: CollectionsLayout {
    PerfFlags.on("aslist") ? .list : PerfFlags.on("asshelves") ? .shelves : storedLayout
  }
  @AppStorage(GuestListsSort.storageKey) private var sort = GuestListsSort.popularity
  @AppStorage(GuestListsSort.descendingKey) private var descending = true

#if os(macOS)
  private static let minimum: CGFloat = 240
  private static let spacing: CGFloat = 20
  private static let rowSpacing: CGFloat = 24
#else
  private static let minimum: CGFloat = 160
  private static let spacing: CGFloat = 14
  private static let rowSpacing: CGFloat = 20
#endif

  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var width: CGFloat = 0

  /// The page margin every grid and shelf takes (`ShelfMetrics`: 20 pt on a narrow page,
  /// 40 pt from 520 pt up), so the cards start where Home's, the catalogue's and Search's do
  /// — not a margin of this page's own (Sasha, 2026-12-05).
  private var inset: CGFloat {
    ShelfMetrics.posters(width: max(width, 1), typeSize: typeSize).inset
  }

  private func sorted(_ lists: [CatalogTitlesClient.ListEntry]) -> [CatalogTitlesClient.ListEntry] {
    switch sort {
    case .popularity:
      return descending ? lists : lists.reversed()
    case .title:
      let ordered = lists.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
      return descending ? ordered.reversed() : ordered
    case .count:
      // Lists whose size the source does not say stay last either way.
      let known = lists.filter { $0.count != nil }.sorted { ($0.count ?? 0) < ($1.count ?? 0) }
      return (descending ? known.reversed() : known) + lists.filter { $0.count == nil }
    }
  }

  var body: some View {
    ScrollView {
      if PerfFlags.on("flatgrid"), groups.count == 1, groups[0].title == nil {
        section(sorted(groups[0].lists))
          .padding(.horizontal, layout == .shelves ? 0 : inset)
          .padding(.vertical, 12)
      } else {
      LazyVStack(alignment: .leading, spacing: layout == .list ? 20 : 28) {
        ForEach(groups) { group in
          VStack(alignment: .leading, spacing: 12) {
            if let title = group.title {
              SectionHeader(title: title, count: group.lists.count.formatted())
                .padding(.horizontal, layout == .shelves ? inset : 0)
            }
            section(sorted(group.lists))
          }
        }
      }
      .padding(.horizontal, layout == .shelves ? 0 : inset)
      .padding(.vertical, 12)
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .toolbar {
      ToolbarItem(placement: .primaryAction) { viewOptions }
    }
  }

  @ViewBuilder
  private func section(_ lists: [CatalogTitlesClient.ListEntry]) -> some View {
    switch layout {
    case .cards:
      LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.minimum), spacing: Self.spacing, alignment: .top)],
                alignment: .leading, spacing: Self.rowSpacing) {
        ForEach(lists) { list in
          if PerfFlags.on("gridonly") {
            VStack(spacing: 6) {
              RoundedRectangle(cornerRadius: 12).fill(.fill.tertiary).aspectRatio(16 / 9, contentMode: .fit)
              Text(list.title).lineLimit(1)
              Text(verbatim: "Всего 1").font(.caption)
            }
          } else {
            GuestListCard(list: list)
          }
        }
      }
    case .shelves:
      // Lazy: a shelf asks for its titles only as it nears the viewport.
      LazyVStack(alignment: .leading, spacing: 28) {
        ForEach(lists) { list in GuestListShelf(list: list) }
      }
    case .list:
      LazyVStack(alignment: .leading, spacing: 8) {
        ForEach(lists) { list in GuestListRow(list: list) }
      }
    }
  }

  /// The kino.pub «Подборки» View menu (`CollectionsView.viewOptions`): look, then Sort.
  private var viewOptions: some View {
    Menu {
      Picker(selection: $storedLayout) {
        ForEach(CollectionsLayout.allCases) { layout in
          Label(layout.titleKey, systemImage: layout.systemImage).tag(layout)
        }
      } label: {
        Text("View Options")
      }
      .pickerStyle(.inline)
      Divider()
      if categorized != nil {
        Toggle(isOn: $groupsByCategory) {
          Text("Collections_GroupCategories")
        }
      }
      Menu {
        SortMenuSections(fields: GuestListsSort.allCases,
                         field: Binding(get: { sort }, set: { sort = $0; descending = $0.prefersDescending }),
                         descending: $descending,
                         titleKey: \.titleKey,
                         descendingTitleKey: \.descendingTitleKey,
                         ascendingTitleKey: \.ascendingTitleKey)
      } label: {
        Label("Sort_By", systemImage: "arrow.up.arrow.down")
      }
    } label: {
      Label(layout.titleKey, systemImage: layout.systemImage)
        .labelStyle(.iconOnly)
    }
    .help(Text(layout.titleKey))
    .accessibilityLabel(Text("View Options"))
  }
}

/// A list's right-click menu: open it, its page on TMDB / Trakt, its link.
private struct GuestListMenu: ViewModifier {
  let list: CatalogTitlesClient.ListEntry
  var enabled = true
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openURL) private var openURL

  @ViewBuilder
  func body(content: Content) -> some View {
    if !enabled { content } else {
    content.contextMenu {
      Button {
        navigationState.push(list.route)
      } label: {
        Label("Open", systemImage: "arrow.up.forward.square")
      }
      if let url = list.webURL {
        Divider()
        Button {
          openURL(url)
        } label: {
          Label(String(format: "Collections_OpenOnSite".localized, url.host()?.replacingOccurrences(of: "www.", with: "") ?? ""),
                systemImage: "safari")
        }
        Button {
#if os(macOS)
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(url.absoluteString, forType: .string)
#elseif canImport(UIKit)
          UIPasteboard.general.string = url.absoluteString
#endif
        } label: {
          Label("Copy Link", systemImage: "link")
        }
      }
    }
    }
  }
}

/// A list's first page (cached by the worker and here): what its card fans and its shelf shows,
/// and the counts under its name. The worker sends the whole list's size (`item_count`) and
/// kino.pub's subscribers and views; a page from before it did is sized only when it is the
/// whole list (fewer than 20 rows).
@MainActor
private enum GuestListFirstPage {
  struct Loaded {
    let cards: [MediaCard]
    let total: Int?
    let watchers: Int?
    let views: Int?
  }

  static func load(_ list: CatalogTitlesClient.ListEntry) async -> Loaded? {
    let metadata = AppContext.shared.metadataService
    guard let page = await metadata.catalogTitles?.tmdbListPage(list.path, page: 1), !Task.isCancelled else { return nil }
    let cards = page.titles.filter { $0.posterPath != nil }.map { HomeCatalog.guestCard($0, images: metadata.images) }
    // Trakt pages drop people, so a short page alone proves nothing when the index has a size.
    let total = page.itemCount ?? (list.count == nil && page.titles.count < 20 ? page.titles.count : nil)
    return Loaded(cards: cards, total: total, watchers: page.watchers, views: page.views)
  }
}

private struct GuestListCard: View {
  let list: CatalogTitlesClient.ListEntry
  @State private var posters: [MediaCard] = []
  @State private var loaded: GuestListFirstPage.Loaded?

  private var linked: some View {
    NavigationLink(value: list.route) {
      // The same words as the signed-in kino.pub card: «Всего 48», subscribers, views.
      CollectionTile(title: list.title,
                     total: (list.count ?? loaded?.total).flatMap { $0 > 0 ? CollectionCounts.titles($0) : nil },
                     stats: CollectionCounts.stats(watchers: loaded?.watchers ?? list.watchers,
                                                   views: loaded?.views ?? list.views),
                     posters: posters)
    }
    .railCardInnerControl()
    .buttonStyle(MediaCardButtonStyle())
    .modifier(GuestListMenu(list: list, enabled: !PerfFlags.on("nomenu")))
    .perfUnless("notask") { $0.task(id: list.id) {
      guard posters.isEmpty, let page = await GuestListFirstPage.load(list) else { return }
      posters = Array(page.cards.prefix(4))
      loaded = page
    }}
  }

  var body: some View {
    if PerfFlags.on("nolink") {
      CollectionTile(title: list.title, total: nil, stats: [], posters: [])
    } else {
      linked
    }
  }
}

/// A list as a shelf of its first titles; the header opens the whole list.
private struct GuestListShelf: View {
  let list: CatalogTitlesClient.ListEntry
  @State private var cards: [MediaCard]?
  @State private var total: Int?
  @State private var failed = false

  var body: some View {
    MediaPosterShelf<Int>(
      title: list.title,
      count: (list.count ?? total).flatMap { $0 > 0 ? $0.formatted() : nil },
      cards: cards ?? [],
      destination: list.route,
      navigationLinkProvider: { card in Route.detailsById(card.id) },
      // Skeleton tiles (not tappable) until the titles come, so the shelf keeps its height;
      // a failed fetch leaves just the header, which still opens the list.
      isPlaceholder: cards == nil && !failed
    )
    .task(id: list.id) {
      guard cards == nil else { return }
      if let page = await GuestListFirstPage.load(list) {
        cards = page.cards
        total = page.total
      } else if !Task.isCancelled {
        failed = true
      }
    }
  }
}

/// A list as one row: its name and size, as the kino.pub page's list look.
private struct GuestListRow: View {
  let list: CatalogTitlesClient.ListEntry

  var body: some View {
    NavigationLink(value: list.route) {
      MediaListRowView(title: list.title,
                       meta: [list.count.flatMap { $0 > 0 ? CollectionCounts.titles($0) : nil }, list.subtitle]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ").nilIfEmpty)
    }
    .buttonStyle(.plain)
    .modifier(GuestListMenu(list: list))
  }
}

private extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// A glyph per genre — kino.pub sends no icons. Every name kino.pub's config lists
/// (film, documentary, TV-show and music genres) has its own; a genre that is also a
/// sidebar place (Аниме, Мультфильм, Документальный…) takes that place's glyph, so the
/// two lists draw it alike (Sasha, 2026-12-01).
enum MacGenreSymbol {
  static func name(for genre: MediaGenre) -> String {
    name(genreID: genre.genreID, title: genre.title)
  }

  /// By our genre id (genres.json), else by the name's stem: TMDB's genres without kino.pub.
  static func name(genreID: String?, title: String) -> String {
    if let id = genreID, let symbol = byGenreID[id] { return symbol }
    // A kino.pub id genres.json does not know yet still finds its stem by name.
    let key = title.lowercased().replacingOccurrences(of: "ё", with: "е")
      .trimmingCharacters(in: .whitespaces)
    return stems.first { key.hasPrefix($0.0) }?.1 ?? "film"
  }

  /// Our genre id (genres.json) → glyph. Keyed by id, never by a name: kino.pub's words
  /// («Он и она») and ours («Отношения») both land on `relationships`.
  private static let byGenreID: [String: String] = [
    "exclusive": "seal",
    // Films and series.
    "action": "flame",
    "adventure": "map",
    "animation": SidebarShelf.cartoons.systemImage,
    "anime": SidebarShelf.anime.systemImage,
    "biography": "person.text.rectangle",
    "comedy": "face.smiling",
    "concert": SidebarShelf.concerts.systemImage,
    "tv-show": "tv",
    "crime": "lock",
    "documentary": SidebarShelf.documentaries.systemImage,
    "dorama": "heart.text.square",
    "drama": "theatermasks",
    "erotic": "18.circle.fill",
    "family": "figure.2.and.child.holdinghands",
    "fantasy": "wand.and.rays",
    "history": "building.columns",
    "horror": "eye",
    "kids": "teddybear",
    "music": "music.note",
    "musical": "music.mic",
    "mystery": "magnifyingglass",
    "news": "newspaper",
    "noir": "cloud.moon.rain",
    "romance": "heart",
    "sci-fi": "sparkles",
    "short": SidebarShelf.shorts.systemImage,
    "soap": "bubble.left.and.text.bubble.right",
    "sport": "sportscourt",
    "stand-up": SidebarShelf.standup.systemImage,
    "supernatural": "moon.haze",
    "theater": "ticket",
    "thriller": "bolt",
    "tv-movie": "tv",
    "vaudeville": "theatermask.and.paintbrush",
    "war": "shield",
    "western": "sun.dust",
    // Documentaries.
    "technology": "laptopcomputer",
    "aviation": "airplane",
    "cars": "car.side",
    "paranormal": "questionmark.diamond",
    "business": "briefcase",
    "general-interest": "books.vertical",
    "space": "moon.stars",
    "universe": "sun.max",
    "survival": "tent",
    "health": "cross.case",
    "celebrities": "star",
    "gold": "crown",
    "art": "paintpalette",
    "disasters": "exclamationmark.triangle",
    "cinema": "movieclapper",
    "pseudoscience": "questionmark.circle",
    "literature": "book",
    "people": "person.2",
    "animals": "pawprint",
    "fashion": "tshirt",
    "science": "atom",
    "education": "graduationcap",
    "ocean": "water.waves",
    "relationships": "heart.circle",
    "discoveries": "lightbulb",
    "politics": "flag",
    "nature": "leaf",
    "aliens": "person.fill.questionmark",
    "psychology": "brain.head.profile",
    "travel": "suitcase.rolling",
    "investigation": "doc.text.magnifyingglass",
    "religion": "hands.sparkles",
    "construction": "hammer",
    "engineering": "gearshape.2",
    "physiology": "lungs",
    "navy": "ferry",
    "photography": "camera",
    "hobbies": "puzzlepiece",
    "ecology": "leaf.arrow.triangle.circlepath",
    // TV shows.
    "quiz": "brain",
    "cooking": "fork.knife",
    "entertainment": "party.popper",
    "reality": "video",
    "talk": "bubble.left.and.bubble.right",
    // Music.
    "music.alternative": "guitars",
    "music.blues": "guitars",
    "music.chillout": "headphones",
    "music.classical": "pianokeys",
    "music.country": "guitars",
    "music.dance": "waveform",
    "music.downtempo": "headphones",
    "music.easy-listening": "music.note",
    "music.electronic": "waveform",
    "music.folk": "guitars",
    "music.hip-hop": "music.mic",
    "music.house": "waveform",
    "music.indie": "guitars",
    "music.industrial": "waveform",
    "music.instrumental": "pianokeys.inverse",
    "music.jazz": "music.quarternote.3",
    "music.k-pop": "music.mic",
    "music.latin": "globe.americas",
    "music.metal": "guitars",
    "music.new-age": "headphones",
    "music.opera": "music.mic",
    "music.pop": "music.mic",
    "music.progressive": "guitars",
    "music.rnb": "music.quarternote.3",
    "music.reggae": "globe.americas",
    "music.rock": "guitars",
    "music.trance": "waveform",
    "music.trip-hop": "headphones",
    "music.vocal": "music.mic",
    "music.world": "globe.europe.africa",
    "music.ballet": "figure.dance",
  ]


  private static let stems: [(String, String)] = [
    ("мелодрам", "heart"), ("драм", "theatermasks"), ("комеди", "face.smiling"),
    ("ужас", "eye"), ("фантаст", "sparkles"), ("фэнтез", "wand.and.rays"),
    ("триллер", "bolt"), ("детектив", "magnifyingglass"), ("мульт", SidebarShelf.cartoons.systemImage),
    ("аниме", SidebarShelf.anime.systemImage), ("документ", SidebarShelf.documentaries.systemImage),
    ("криминал", "lock"), ("приключ", "map"), ("семейн", "figure.2.and.child.holdinghands"),
    ("воен", "shield"), ("истор", "building.columns"), ("музык", "music.note"),
    ("спорт", "sportscourt"), ("биограф", "person.text.rectangle"), ("детск", "teddybear"),
    ("реалити", "video"), ("ток-шоу", "bubble.left.and.bubble.right"), ("новост", "newspaper"),
    ("кулинар", "fork.knife"), ("путешеств", "suitcase.rolling"), ("природ", "leaf"),
    ("наук", "atom"), ("концерт", SidebarShelf.concerts.systemImage),
  ]
}
#endif

#if os(macOS)
import AppKit

/// Pins the sidebar column of the split view it sits in, as the TV app's is: one width,
/// no collapsing, the divider does not move. Used by the main window and the Settings
/// window; `SidebarCollapseLock` keeps every sidebar from collapsing at all.
///
/// Runs each time the window comes up, so a sidebar dragged shut or to another width
/// in an earlier session (Sasha's Settings window, 2026-11-08: dragged to zero and no way
/// back) is open at its width again on the next open. Put it on the detail column too:
/// a collapsed sidebar's own content may not come back to run it.
struct MacFixedSidebar: NSViewRepresentable {
  let width: CGFloat

  func makeNSView(context: Context) -> NSView { Probe(width: width) }
  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class Probe: NSView {
    let width: CGFloat
    init(width: CGFloat) {
      self.width = width
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      // The limits at once, as constraints the layout under way picks up; the divider on
      // the next turn and only if it is still off (a width from an earlier session):
      // moving it here laid the split view out inside its own layout («It's not legal to
      // call -layoutSubtreeIfNeeded…», Sasha, 2026-11-24).
      pin(movesDivider: false)
      DispatchQueue.main.async { [weak self] in self?.pin(movesDivider: true) }
    }

    private func pin(movesDivider: Bool) {
      var view: NSView? = superview
      while let current = view, !(current is NSSplitView) { view = current.superview }
      guard let split = view as? NSSplitView,
            let controller = split.delegate as? NSSplitViewController,
            let sidebar = controller.splitViewItems.first else { return }
      sidebar.canCollapse = false
      sidebar.canCollapseFromWindowResize = false
      sidebar.minimumThickness = width
      sidebar.maximumThickness = width
      sidebar.holdingPriority = .defaultHigh
      if sidebar.isCollapsed { sidebar.isCollapsed = false }
      if movesDivider, split.arrangedSubviews.first?.frame.width != width {
        split.setPosition(width, ofDividerAt: 0)
      }
    }
  }
}
#endif

/// The sections' long-lived models, keyed by section: made on the first visit and handed
/// back on every later one.
@MainActor
final class SectionModels {
  private var models: [String: AnyObject] = [:]

  func model<Model: AnyObject>(_ key: String, make: () -> Model) -> Model {
    if let model = models[key] as? Model { return model }
    let model = make()
    models[key] = model
    return model
  }
}

#if os(macOS)
/// Tells a click on the selected sidebar row from the click that selected it, and one
/// click from the same click reported twice (by the row and by the list).
final class SidebarReselectGuard {
  var pickedAt = Date.distantPast
  private var reselectedAt = Date.distantPast
  static let settle: TimeInterval = 0.35

  func allows(at now: Date) -> Bool {
    guard now.timeIntervalSince(pickedAt) > Self.settle,
          now.timeIntervalSince(reselectedAt) > Self.settle else { return false }
    reselectedAt = now
    return true
  }
}

private extension View {
  func sidebarReselect(_ tab: NavigationTabs, using action: @escaping (NavigationTabs) -> Void) -> some View {
    simultaneousGesture(TapGesture().onEnded { action(tab) })
  }
}

/// A sidebar row that is a place of its own and opens onto narrowed rows under it —
/// Mail's All Inboxes › iCloud / Google (Sasha, 2026-11-29). The parent stays selectable;
/// the disclosure triangle only shows or hides the children. Each child is the same page
/// with a `MediaKindFilter`, so any mixed list (Catalog next) can take the same group.
struct SidebarKindGroup: View {
  let title: String
  let systemImage: String
  let tag: NavigationTabs
  let kindTag: (MediaKindFilter) -> NavigationTabs
  @Binding var isExpanded: Bool
  let reselect: (NavigationTabs) -> Void

  var body: some View {
    DisclosureGroup(isExpanded: $isExpanded) {
      ForEach(MediaKindFilter.kinds) { kind in
        Label(kind.title, systemImage: kind.systemImage)
          .tag(kindTag(kind))
          .sidebarReselect(kindTag(kind), using: reselect)
      }
    } label: {
      Label(title, systemImage: systemImage)
        .tag(tag)
        .sidebarReselect(tag, using: reselect)
    }
  }
}
#endif

#if os(iOS) || os(visionOS)
/// When the horizontal size class last changed. A reference held in `@State`, written
/// from the body without invalidating it: the new tab bar calls the selection setter
/// within the same update, before any `onChange` would run.
@MainActor
final class SizeClassSwap {
  private var last: UserInterfaceSizeClass??
  private var changedAt: Date = .distantPast

  func note(_ sizeClass: UserInterfaceSizeClass?) {
    if let last, last != sizeClass { changedAt = Date() }
    last = .some(sizeClass)
  }

  var isRecent: Bool { Date().timeIntervalSince(changedAt) < 1 }
}
#endif

#if os(iOS) || os(visionOS)
/// The section the iPhone's first tab shows: Home, or a place its glass menu switched it
/// to (UHF's «Home ⌄», Sasha 2026-12-01). Remembered across launches.
@Observable
@MainActor
final class PhoneSection {
  private static let storageKey = "phoneSectionPlace"
  /// Open on the section picked last time instead of Главная. Off by default (Sasha,
  /// 2026-12-01: a setting, in Settings › Sections).
  static let remembersKey = "phoneSectionRemembers"

  var place: SidebarPlace? {
    didSet {
      // Only a real change reaches the defaults. `@State` builds a fresh instance on every
      // init of `TabsNavigationView`, i.e. on every `RootView` body, and with the Xcode 26
      // toolchain `init` goes through this setter. An unconditional write was a defaults
      // change on each body; `RootView`'s `@AppStorage` heard it and ran its body again:
      // `RootView` re-laid itself out forever on guest Home, with UIKit asserting
      // «Observation tracking feedback loop detected» and the main thread never idle
      // (iOS 26.5 CI: XCUITest idle waits timed out, the unit-test host never connected).
      let raw = place?.rawValue
      guard UserDefaults.standard.string(forKey: Self.storageKey) != raw else { return }
      UserDefaults.standard.set(raw, forKey: Self.storageKey)
    }
  }

  init() {
    place = UserDefaults.standard.bool(forKey: Self.remembersKey)
      ? UserDefaults.standard.string(forKey: Self.storageKey).flatMap(SidebarPlace.init(rawValue:))
      : nil
  }

  /// The tab value, and the stack, of what the first tab shows.
  var tab: NavigationTabs { place?.tab ?? .home }

  /// What the menu offers: the catalogue's places (Library's are «Смотрю» and «Моё»),
  /// but not one the bar already has a tab for (Series once put there in Settings). No
  /// ticks: every one is a tap away here, and the tab bar keeps its own settings
  /// (Sasha, 2026-12-01).
  static func offered(barTabs: Set<NavigationTabs>) -> [SidebarPlace] {
    SidebarPlace.places(in: .browse).filter { !barTabs.contains($0.tab) }
  }
}

extension EnvironmentValues {
  /// Set on the first tab's content only; `RouteStack` puts the menu on its root and
  /// hands its pages nil.
  @Entry var phoneSection: PhoneSection?
}

/// Keeps the first tab and the selection in step: a pick in the menu selects the new
/// section's tab; anything that selects Home (a deep link, Top Shelf) brings Home back
/// into the tab, and anything that selects a section the bar has no tab for (the
/// player's way back) brings that section in.
private struct PhoneSectionSync: ViewModifier {
  let section: PhoneSection
  let barTabs: Set<NavigationTabs>
  @Environment(NavigationState.self) private var navigationState

  func body(content: Content) -> some View {
    content
      .onAppear(perform: dropUnavailablePlace)
      .onChange(of: barTabs) { dropUnavailablePlace() }
      .onChange(of: section.place) { old, _ in
        if navigationState.selectedTab == (old?.tab ?? .home) {
          navigationState.selectedTab = section.tab
        }
      }
      .onChange(of: navigationState.selectedTab) { _, tab in
        guard FeatureFlags.phoneSectionMenuEnabled, tab != section.tab else { return }
        if tab == .home {
          section.place = nil
        } else if let place = SidebarPlace.place(for: tab),
                  PhoneSection.offered(barTabs: barTabs).contains(place) {
          section.place = place
        }
      }
  }

  /// A section put in the bar, or no longer offered, is not the first tab's any more.
  private func dropUnavailablePlace() {
    guard let place = section.place else { return }
    if !PhoneSection.offered(barTabs: barTabs).contains(place) {
      section.place = nil
    }
  }
}

/// UHF's «Home ⌄»: the first tab's page named by a glass button at the leading end of
/// the bar, in place of the title. Its menu switches the tab to another section of the
/// catalogue — the menu's own picker, nothing drawn by hand. The glass is the toolbar's own (iOS 26).
struct PhoneSectionMenuChrome: ViewModifier {
  let section: PhoneSection?

  func body(content: Content) -> some View {
    if let section {
      content
        .toolbar(removing: .title)
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            PhoneSectionMenuButton(section: section)
          }
        }
    } else {
      content
    }
  }
}

private struct PhoneSectionMenuButton: View {
  let section: PhoneSection
  @ObservedObject private var store = SectionVisibilityStore.shared

  private var barTabs: Set<NavigationTabs> {
    Set(store.visibleBrowseTabs.map(\.tab))
  }

  var body: some View {
    let offered = PhoneSection.offered(barTabs: barTabs)
    Menu {
      Picker(selection: Binding(get: { section.place }, set: { section.place = $0 })) {
        Label("Home", systemImage: "house").tag(SidebarPlace?.none)
        Section {
          // A kind picked in «Ещё» joins the list, ticked, while it is the one shown:
          // the submenu row can't carry a value (no second line on iOS 27.3).
          ForEach(offered.filter { $0.shelf == nil || $0 == section.place }) { place in
            Label(place.title, systemImage: place.systemImage).tag(Optional(place))
          }
        }
      } label: {
        EmptyView()
      }
      .pickerStyle(.inline)

      // kino.pub's kinds (Anime, Cartoons, 4K…) one level down: fifteen rows in one menu
      // ran past the screen. Its own picker on the same selection, so the pick is ticked.
      let kinds = offered.filter { $0.shelf != nil }
      if !kinds.isEmpty {
        Section {
          Picker(selection: Binding(get: { section.place }, set: { section.place = $0 })) {
            ForEach(kinds) { place in
              Label(place.title, systemImage: place.systemImage).tag(Optional(place))
            }
          } label: {
            Label("SectionMenuMore", systemImage: "ellipsis.circle")
          }
          .pickerStyle(.menu)
        }
      }
    } label: {
      HStack(spacing: 6) {
        Text(section.place?.title ?? "Home".localized)
                .font(.title2.weight(.semibold))
        Image(systemName: "chevron.down")
          .font(.caption.bold())
      }
      // The capsule's own leading inset, doubled: the name sat tight on the glass's
      // edge (Sasha, 2026-12-01).
      .padding(.leading, 6)
      .padding(.trailing, 5)
      .fixedSize()
    }
    .accessibilityLabel(Text(section.place?.title ?? "Home".localized))
  }
}
#endif

/// The orders the iPad sidebar offers for the bookmark folders — what a `Bookmark` knows
/// about itself: when it changed, when it was made, its name, how many titles it holds.
/// «Date Updated» is the order every other folder list keeps (`recentlyUpdatedFirst`).
enum BookmarkFolderSort: String, CaseIterable, Identifiable {
  case recentlyUpdated, recentlyAdded, title, itemCount

  static let storageKey = "sidebarBookmarkFolderSort"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .recentlyUpdated: "Sort_RecentlyUpdated".localized
    case .recentlyAdded: "Sort_RecentlyAdded".localized
    case .title: "Sort_Title".localized
    case .itemCount: "Sort_ItemCount".localized
    }
  }

  /// Ties fall back to the shared order, so equal names or counts never shuffle.
  func sorted(_ folders: [Bookmark]) -> [Bookmark] {
    let base = folders.recentlyUpdatedFirst()
    switch self {
    case .recentlyUpdated:
      return base
    case .recentlyAdded:
      return base.enumerated()
        .sorted { ($0.element.created, -$0.offset) > ($1.element.created, -$1.offset) }
        .map(\.element)
    case .title:
      return base.enumerated()
        .sorted {
          switch $0.element.title.localizedStandardCompare($1.element.title) {
          case .orderedAscending: true
          case .orderedDescending: false
          case .orderedSame: $0.offset < $1.offset
          }
        }
        .map(\.element)
    case .itemCount:
      // kino.pub sends the count as a string.
      return base.enumerated()
        .sorted { (Int($0.element.count) ?? 0, -$0.offset) > (Int($1.element.count) ?? 0, -$1.offset) }
        .map(\.element)
    }
  }
}

#if os(iOS) || os(visionOS)
/// Where the iPad sidebar's own Edit is kept between launches (`TabsNavigationView`'s
/// `padCustomization`): read once, written back on every change.
enum PadSidebarCustomization {
  // «.v4»: Подписки and Закладки are tabs of their own and «Моё» a sidebar-only section
  // (2026-12-02); a v3 layout kept «Моё» in the bar and its rows under other ids.
  static let storageKey = "padSidebarCustomization.v4"

  static func load() -> TabViewCustomization {
    guard let data = UserDefaults.standard.data(forKey: storageKey),
          let stored = try? JSONDecoder().decode(TabViewCustomization.self, from: data) else {
      return TabViewCustomization()
    }
    return stored
  }

  static func save(_ customization: TabViewCustomization) {
    guard let data = try? JSONEncoder().encode(customization) else { return }
    UserDefaults.standard.set(data, forKey: storageKey)
  }
}
#endif

#if !os(tvOS)
extension TabsNavigationView {
  /// kino.pub's genres when it is connected, TMDB's without it.
  @ViewBuilder
  fileprivate var genresContent: some View {
    if hasSource {
      MacGenresView()
    } else {
      GuestGenresView()
    }
  }
}
#endif
