//
//  PiraticApp.swift
//  Piratic

import SwiftUI
import KinoPubBackend
import PiraticKit
import PiraticUI
import PiraticMetadata
import PiraticLogging
import OSLog
import QuartzCore

#if os(macOS)
/// Drops window autosave keys named after a SwiftUI type (`NSWindow Frame
/// SwiftUI.WindowGroup<…>`, `NSSplitView Subview Frames SwiftUI.WindowGroup<…>`). They
/// came from the library `WindowGroup` before it had an id: the type name embeds a code
/// address, so every build left a new pair behind (1,871 keys, 4.5 MB of key names on
/// Sasha's Mac, past the 4 MB CFPreferences limit). Keys under a scene id are kept.
/// Runs each launch: after the first it walks a domain of a few dozen keys.
enum WindowAutosaveHygiene {
  static let typeNamedPrefixes = ["NSWindow Frame SwiftUI.", "NSSplitView Subview Frames SwiftUI."]

  static func removeTypeNamedKeys(defaults: UserDefaults = .standard,
                                  domain: String? = Bundle.main.bundleIdentifier) {
    guard let domain, let stored = defaults.persistentDomain(forName: domain) else { return }
    let stale = stored.keys.filter { key in typeNamedPrefixes.contains { key.hasPrefix($0) } }
    guard !stale.isEmpty else { return }
    stale.forEach(defaults.removeObject(forKey:))
    Logger.app.info("Removed \(stale.count) type-named window autosave keys")
  }
}
#endif

enum WindowSize {
  static let macos = CGSize(width: 960, height: 580)

  /// Opening size on launch, scaled up from `macos` (the enforced minimum) toward
  /// roughly a 1280x880 window instead of letting the system pick its own default.
  static let macosDefault = CGSize(width: macos.width * 4 / 3, height: macos.height * 4 / 3)
}

#if os(macOS)
/// The value a standalone title window carries. The known listing paints immediately;
/// only the item id participates in identity, so choosing the same title again activates
/// its existing window instead of opening another one.
struct TitleWindowRequest: Codable, Hashable {
  let itemID: Int
  let knownItem: MediaItem?

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.itemID == rhs.itemID }
  func hash(into hasher: inout Hasher) { hasher.combine(itemID) }

  var route: Route { knownItem.map(Route.details) ?? .detailsById(itemID) }
}

@MainActor
enum TitleWindow {
  static let id = "title"
  static var opener: OpenWindowAction?

  static func open(_ request: TitleWindowRequest) {
    guard let opener else {
      Logger.app.error("Title window: no window opener yet")
      return
    }
    opener(id: id, value: request)
  }
}
#endif

@main
struct PiraticApp: App {

  static let libraryWindowID = "library"
  
  /// Shared on iOS / tvOS (one scene). On macOS each library window owns its own
  /// `NavigationState` via `MacLibraryNavigationHost` so Finder-style tabs stay
  /// independent; this instance is only a fallback for the player window when no
  /// library origin was recorded.
  @State var navigationState = NavigationState()
  @State private var errorHandler = ErrorHandler()
  @State private var appLanguage = AppLanguage.shared
  @StateObject var networkMonitor = NetworkMonitor()
  @StateObject var authState = AuthState(authService: AppContext.shared.authService,
                                         accessTokenService: AppContext.shared.accessTokenService,
                                         handlesAppWideAuthEvents: true)
  
#if os(macOS)
  @State private var windowSettings = WindowSettings()
  /// Finder / Photos style: icon + title in the unified toolbar; user can change
  /// it from View ›. Bound so the choice sticks across launches (KP-105).
  @AppStorage("ToolbarLabelStyle") private var toolbarLabelStyle: ToolbarLabelStyle = .titleAndIcon
#endif
  
#if os(iOS) || os(visionOS) || os(tvOS)
  @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
#endif

#if os(macOS)
  @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
#endif

  init() {
    // Before anything reads a flag: the launch-time ones are pinned here for the session.
    MainActor.assumeIsolated {
      FeatureFlag.applyAtLaunch()
      // Hangs, crashes and launch times as the system measured them (MetricKit), kept on
      // the device for Settings › Advanced › Diagnostics. Launch counts to Home's content.
      DiagnosticReports.start()
      DiagnosticReports.beginLaunchToContent()
      Artwork.startRememberingDisplayScale()
      // Cards draw a spinner where Play sits while their press loads a stream.
      MediaCardLaunchSpinner.install()
      // Align AppleLanguages with selectedLanguage before any string lookup.
      _ = AppLanguage.shared
      // Before the first screen reads a setting another device changed meanwhile.
      SettingsCloudSync.shared.start()
      // Trailer previews report where their picture starts past a logo; kept and shared.
      TrailerIntroMemory.start { AppContext.shared.metadataService.tvoeTrailers }
    }
    // First thing: the proxy only records requests made after it is installed, and the
    // launch traffic is the whole reason it exists.
    NetworkDiagnostics.start()
    // Restore streaming if it was left on — but never turn it on by default: enabling it
    // is what triggers the local-network permission prompt.
    if UserDefaults.standard.bool(forKey: DiagnosticsSettings.remoteLoggingKey) {
      MainActor.assumeIsolated { NetworkDiagnostics.setRemoteLoggingEnabled(true) }
    }
    HLSAudioLabeler.removeLegacyTemporaryFiles()
#if os(macOS)
    MainActor.assumeIsolated { SidebarCollapseLock.install() }
    WindowAutosaveHygiene.removeTypeNamedKeys()
#endif
#if os(tvOS)
    // Rejected moves only — not the per-move hierarchy sweep.
    MainActor.assumeIsolated { FocusLog.startRejectionTrace() }
#endif
#if os(tvOS) && DEBUG
    // One observer under both SwiftUI and UIKit — see `FocusLog.startGlobalTrace`.
    MainActor.assumeIsolated { FocusLog.startGlobalTrace() }
#endif
  }

  var body: some Scene {
    // A stable id, not the default: without one AppKit names the window's frame and
    // split-view autosave keys after the scene's full SwiftUI type, which carries a code
    // address that changes with every build. Each build added two ~2 KB keys until the
    // preferences file passed 4 MB (`WindowAutosaveHygiene`, Sasha 2026-11-29).
    WindowGroup(id: Self.libraryWindowID) {
#if os(macOS)
      // One NavigationState per library window / tab so Finder-style tabs stay independent.
      MacLibraryNavigationHost { navigation in
        libraryRoot(navigation: navigation)
      }
#else
      libraryRoot(navigation: navigationState)
#endif
    }
#if os(macOS)
    .windowResizability(.contentSize)
    .defaultSize(width: WindowSize.macosDefault.width, height: WindowSize.macosDefault.height)
    // Always present the library on launch. Settings (and any other restorable
    // secondary `Window`) can reopen alone; with the default `.automatic` launch
    // behavior the primary `WindowGroup` then stays closed because "another scene
    // already presented" — closing Settings leaves a running app with no UI until
    // the Dock icon is clicked. `.presented` keeps Settings restoration and still
    // opens the main window beside it (Apple's `defaultLaunchBehavior`).
    .defaultLaunchBehavior(.presented)
    // Unified toolbar with the page's title in it, as the TV app's: large beside Back,
    // inline once the page scrolls (`toolbarTitleDisplayMode(.inlineLarge)` per page).
    .windowToolbarStyle(.unified(showsTitle: true))
    // Icon + title by default (Filters, Sort, …), as Finder; View › can switch to
    // icon-only. Listing Labels always carry a title so this style has something to show.
    // Written only on a real change. SwiftUI writes the toolbar's label style back into
    // this binding each time a page restyles the window toolbar (the title page does as
    // its hero goes under it). Through `@AppStorage` even the same value posts
    // `UserDefaults.didChangeNotification`, and every `@AppStorage` view in the window —
    // RootView, the whole title page — ran its body again in that frame: a ~95 ms stall
    // on every crossing, measured with Instruments (Sasha, 2026-11-29).
    .windowToolbarLabelStyle(Binding(
      get: { toolbarLabelStyle },
      set: { if $0 != toolbarLabelStyle { toolbarLabelStyle = $0 } }
    ))
    // New Window / new tab are system-owned again (each window has its own
    // NavigationState). Open Recent stays under File, as IINA lists its files.
    .commands {
      AboutCommands()
      SettingsCommands()
#if DEBUG
      UILabCommands()
#endif
      CommandGroup(after: .newItem) { OpenRecentMenu() }
      // Keep for when `.sidebarAdaptable` returns — hide View → Hide Sidebar.
      // Harmless with classic `.tabBarOnly` (no sidebar chrome).
      CommandGroup(replacing: .sidebar) { }
      // Into the system View menu — `CommandMenu("View")` would add a second View.
      ListArrangementCommands()
      // The player window's slide-out list (`PlayerSidebar`).
      PlayerSidebarCommands()
      // The live player's controls, three ways to compare (Sasha, 2026-12-02).
      LiveControlsStyleCommands()
      // Back / Forward for the front window, Finder's Go menu.
      MacNavigationCommands()
    }
#endif

#if os(macOS)
    // Explicit «Open in New Window» on a title, as in Notes and Music. It is a detail
    // window, not another library shell: no sidebar, and external links stay with the
    // library window instead of opening one of these scenes.
    WindowGroup(id: TitleWindow.id, for: TitleWindowRequest.self) { $request in
      if let request {
        MacLibraryNavigationHost { navigation in
          titleRoot(request: request, navigation: navigation)
        }
      }
    }
    .handlesExternalEvents(matching: [])
    // A value-driven WindowGroup otherwise presents an empty scene at launch. This scene
    // exists only when a card explicitly asks for its title in a separate window.
    .defaultLaunchBehavior(.suppressed)
    // Explicit means explicit: do not resurrect title windows on the next launch.
    .restorationBehavior(.disabled)
    .commandsRemoved()
    .windowResizability(.contentSize)
    .defaultSize(width: WindowSize.macosDefault.width, height: WindowSize.macosDefault.height)
    .windowToolbarStyle(.unified(showsTitle: true))
    .windowToolbarLabelStyle(Binding(
      get: { toolbarLabelStyle },
      set: { if $0 != toolbarLabelStyle { toolbarLabelStyle = $0 } }
    ))

    // The player is its own window rather than a page inside the library window, the way
    // the stock TV app lifts a film out of the page it was on. That window's title bar is
    // where the film's name and the close button come from — a pushed player screen had
    // neither, and no way out once playback began.
    // Player › Customize Controls…: sliders over a playing channel.
    Window("Live Controls Tuning".localized, id: MacLiveTuningView.windowID) {
      MacLiveTuningView()
    }
    .windowResizability(.contentSize)
    .windowLevel(.floating)
    .defaultPosition(.topTrailing)
    .restorationBehavior(.disabled)

    Window("Player", id: PlaybackWindowState.windowID) {
      PlayerWindowContent(fallbackNavigation: navigationState)
        .listedInWindowMenu(disallowTabbing: true)
        .environmentObject(authState)
        .environment(errorHandler)
        .environmentObject(networkMonitor)
        // Full screen hides the title bar with the menu bar, revealed from the top edge,
        // as the TV app and QuickTime do. The playlist button (`PlayerSidebar`) made the
        // title bar a toolbar, and a toolbar stays on screen in full screen by default: a
        // grey strip with the episode name over the film (Sasha, 2026-12-07). ⌃⌘S still
        // opens the list. (A View modifier, not a Scene one.)
        .windowToolbarFullScreenVisibility(.onHover)
//        // .preferredColorScheme(.dark)
    }
    // Off the Window menu: the only way in is pressing Play. A menu item opens the scene
    // with nothing to play, which is just an empty black window.
    .commandsRemoved()
    // And don't let the system reopen it at launch for the same reason — a restored
    // player window has no film in it.
    .restorationBehavior(.disabled)
    // Free resizing: a film is worth as much of the display as the viewer wants to give it.
    .windowResizability(.automatic)
    // Open at the shape of the video, not at whatever the last window happened to be —
    // a 16:9 film in a wide short window is all black bars. Everything kino.pub serves is
    // 16:9; a different aspect just letterboxes inside a correctly-sized window instead of
    // opening wrong.
    .defaultWindowPlacement { _, context in
      // On the display of the window Play was pressed in: the system's default display
      // is the built-in one even when that window sits on another (a Sidecar iPad,
      // 2026-12-10), and the placement context offers no other display on the Mac.
      let source = MainActor.assumeIsolated { PlayerWindowScreen.sourceVisibleRect(default: context.defaultDisplay) }
      let visible = source ?? context.defaultDisplay.visibleRect
      let width = min(visible.width * 0.8, visible.height * 0.8 * (16.0 / 9.0))
      let size = CGSize(width: width, height: width * 9.0 / 16.0)
      guard source != nil else { return WindowPlacement(.center, size: size) }
      return WindowPlacement(CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2),
                             size: size)
    }

    // Custom Settings window (not SwiftUI `Settings` scene) so we own the chrome —
    // System Settings–style sidebar + toolbar. Opened via App menu / ⌘, / profile button.
    Window("Settings", id: SettingsWindow.id) {
      SettingsView()
        .listedInWindowMenu(disallowTabbing: true)
        .environment(windowSettings)
        .environmentObject(authState)
        .environment(errorHandler)
//        // .preferredColorScheme(.dark)
    }
    .windowResizability(.contentSize)
    .defaultSize(width: 720, height: 520)
    .commandsRemoved()

    // Window › Activity ⌥⌘L, as the TV app on the Mac has it: what is downloading, with
    // pause and Simultaneous Downloads. The scene lists itself in the Window menu.
    Window("Activity", id: ActivityWindow.id) {
      DownloadsActivityView(center: AppContext.shared.downloadsCenter)
        .listedInWindowMenu(disallowTabbing: true)
    }
    .keyboardShortcut("l", modifiers: [.command, .option])
    .defaultSize(width: 420, height: 420)
    .restorationBehavior(.disabled)

    // About Piratic is AppKit's standard panel (`MacAboutPanel`); these two are what
    // other Mac apps keep beside it, opened from the Help menu.
    Window("Licenses", id: AboutWindow.licensesID) {
      MacLicensesWindowContent()
        .listedInWindowMenu(disallowTabbing: true)
    }
    .defaultSize(width: 520, height: 560)
    .restorationBehavior(.disabled)
    .commandsRemoved()

    Window("What's new", id: AboutWindow.whatsNewID) {
      MacWhatsNewWindowContent()
        .listedInWindowMenu(disallowTabbing: true)
    }
    .defaultSize(width: 520, height: 620)
    .restorationBehavior(.disabled)
    .commandsRemoved()

#if DEBUG
    // UI labs — A/B chrome (adaptable TabView vs locked NavigationSplitView).
    // Open from Window menu, Advanced Settings, or the in-lab toolbar.
    WindowGroup("UI Lab", id: UILabWindow.id, for: UILabChrome.self) { $chrome in
      UILabRoot(initialChrome: chrome ?? .adaptableSidebar)
        .frame(minWidth: 1100, minHeight: 700)
//        // .preferredColorScheme(.dark)
    }
    .defaultSize(width: 1200, height: 800)
    .windowResizability(.contentSize)
    .restorationBehavior(.disabled)
#endif
#endif
  }

  /// Environment and appearance shared by the library and standalone title windows.
  @ViewBuilder
  private func configuredRoot<Content: View>(_ content: Content,
                                             navigation: NavigationState) -> some View {
    content
      // «Продолжить с … / Смотреть сначала» for a watched video pressed in this window.
      .resumeQuestionDialog()
      .capturesPageColorScheme()
#if !os(tvOS) && !os(visionOS)
      // Monochrome accent for now (Sasha, 2026-10-30): black in light, white in dark —
      // the selected tab, list glyphs, links — instead of the system blue.
      // Not on visionOS: its window glass is always dark, so `.primary` is white and
      // fills bordered/prominent buttons and toolbar items white-on-white; the system
      // tint there is already neutral.
      .tint(.primary)
#endif
      // Hover pictures on cards come from the worker the title page uses.
      .environment(\.titleImageRoute, AppContext.shared.metadataService.images)
      .environment(navigation)
      .environmentObject(authState)
      .environment(errorHandler)
      .environmentObject(networkMonitor)
#if os(macOS)
      .environment(windowSettings)
#endif
      .piraticLaunchColorScheme()
      .piraticAppearancePreference()
      .piraticAppLanguage(appLanguage)
  }

  /// Shared chrome around `RootView` for every library window. `navigation` is
  /// per-window on macOS and the single app-owned instance elsewhere.
  @ViewBuilder
  private func libraryRoot(navigation: NavigationState) -> some View {
    configuredRoot(RootView(), navigation: navigation)
#if os(macOS)
      // Prefer an already-open library window for URLs and user activities. Without this
      // SwiftUI's macOS default is a fresh WindowGroup scene for every external link.
      .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
#endif
      .onAppear { ShellRemount.shared.navigation = navigation }
      // A tapped new-episode notification: its title, from Watch Now.
      .onChange(of: NotificationRoute.shared.pendingTitleID, initial: true) { _, id in
        guard let id else { return }
        NotificationRoute.shared.pendingTitleID = nil
        let ticket = PlayerExit.ticket()
        Task {
          guard await PlayerExit.leave(navigation, ticket: ticket) else { return }
          navigation.selectBrowseTab(.home)
          navigation.mainRoutes = [.detailsById(id)]
        }
      }
      // `-PIRATICOpenTMDB "movie/1479429:2026:Sandiwara"`: a title kino.pub does not have,
      // as a filmography «Недоступно» card opens it (`ExternalTitle`). Signed out too: the
      // page needs no kino.pub account. Runs again on sign-in, as the shell may remount.
      .task(id: authState.userState) {
        guard let raw = UserDefaults.standard.string(forKey: "PIRATICOpenTMDB") else { return }
        let parts = raw.split(separator: ":", maxSplits: 2).map(String.init)
        let key = parts[0].split(separator: "/")
        guard key.count == 2, let tmdbID = Int(key[1]) else { return }
        let title = ExternalTitle(tmdbID: tmdbID, isSeries: key[0] == "tv")
        // Year 0: opened as a credit with no day is (`ExternalTitle.undatedHints`).
        if parts.count > 1, Int(parts[1]) == 0 { ExternalTitle.noteRelease(itemID: title.itemID, day: nil) }
        navigation.selectBrowseTab(.home)
        navigation.mainRoutes = [.details(title.item(title: parts.count > 2 ? parts[2] : "",
                                                     originalTitle: nil,
                                                     year: parts.count > 1 ? Int(parts[1]) : nil,
                                                     posterURL: nil))]
      }
      // `-PIRATICPerfWalk auto|<id>,<id>…`: opens title pages one after another and logs
      // how long the main thread stalled on each (`perf walk` lines, category app). Release
      // builds too: that is where the number means something. Each title twice, the first
      // open of the run is the one that pays for first-use costs.
      .task(id: authState.userState) {
        guard authState.userState == .authorized,
              let raw = UserDefaults.standard.string(forKey: "PIRATICPerfWalk") else { return }
        await PerfWalk.run(raw, navigation: navigation)
      }
#if os(macOS)
      // `-PIRATICPerfScroll home|collections[:<group>]`: scrolls a page and sweeps the
      // pointer over its cards, logging dropped frames (`perf scroll` lines). Signed out too.
      .task {
        guard let raw = UserDefaults.standard.string(forKey: "PIRATICPerfScroll") else { return }
        await PerfScroll.run(raw, navigation: navigation)
      }
#endif
      // A Spotlight result or a Siri request (`OpenTitleIntent`, `ResumeTitleIntent`).
      .onChange(of: SystemRoute.shared.pending, initial: true) { _, link in
        guard let link else { return }
        SystemRoute.shared.pending = nil
        let ticket = PlayerExit.ticket()
        Task {
          guard await PlayerExit.leave(navigation, ticket: ticket) else { return }
          TopShelfRouter.open(link, navigation: navigation)
        }
      }
      // A title page handed over from another device, or a Siri suggestion to open it.
      .onContinueUserActivity(TitleUserActivity.type) { activity in
        guard let id = TitleUserActivity.itemID(of: activity) else { return }
        let ticket = PlayerExit.ticket()
        Task {
          guard await PlayerExit.leave(navigation, ticket: ticket) else { return }
          TopShelfRouter.open(.title(id), navigation: navigation)
        }
      }
#if os(iOS) || os(visionOS)
      // A Lock Screen «Resume …» Siri Suggestion (`PlayMediaDonation`).
      .onContinueUserActivity(PlayMediaDonation.activityType) { activity in
        guard let id = PlayMediaDonation.itemID(of: activity) else { return }
        let ticket = PlayerExit.ticket()
        Task {
          guard await PlayerExit.leave(navigation, ticket: ticket) else { return }
          TopShelfRouter.open(.play(id), navigation: navigation)
        }
      }
#endif
      // Piratic OAuth redirects (`piratic://myanimelist`, `piratic://shikimori`) and
      // title links (`piratic://title/…`, `piratic://play/…`: Top Shelf, Shortcuts).
      // Account token exchange is not wired yet.
      .onOpenURL { url in
        if let redirect = PiraticOAuthRedirect(url: url) {
          Logger.app.info("OAuth redirect reserved: \(String(describing: redirect))")
          return
        }
        guard let link = TopShelfLink(url: url) else { return }
        let ticket = PlayerExit.ticket()
        Task {
          guard await PlayerExit.leave(navigation, ticket: ticket) else { return }
          TopShelfRouter.open(link, navigation: navigation)
        }
      }
#if DEBUG
      // `-PIRATICOpenItem <id>`: open on a title's page, for screenshots of a live
      // detail page without walking there.
      .task(id: authState.userState) {
        guard authState.userState == .authorized,
              let id = Int(UserDefaults.standard.string(forKey: "PIRATICOpenItem") ?? "")
        else { return }
        navigation.selectBrowseTab(.home)
        navigation.mainRoutes = [.detailsById(id)]
      }
      // `-PIRATICPlayEpisode <item>:<season>:<episode>`: straight into the player on one
      // episode, the way a Continue Watching card resolves it — for checking what the
      // player decides (the `tracks ·` log lines) without walking there.
      .task(id: authState.userState) {
        guard authState.userState == .authorized,
              let raw = UserDefaults.standard.string(forKey: "PIRATICPlayEpisode") else { return }
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3 else { return }
        do {
          var item = try await AppContext.shared.contentService.fetchDetails(for: "\(parts[0])").item
          item.stampSeasons()
          AppContext.shared.localProgressStore.cacheItem(item)
          guard let season = item.seasons?.first(where: { $0.number == parts[1] }),
                let episode = season.episodes.first(where: { $0.number == parts[2] }) else { return }
          let stamped = episode.stamped(season: season.number, mediaId: item.id,
                                        seriesTitle: episode.seriesTitle)
          navigation.push(.player(stamped, token: UUID()))
        } catch {
          Logger.app.error("PIRATICPlayEpisode: \(error)")
        }
      }
      // `-PIRATICPlayChannel <id>`: straight into the live player on one TV channel — for
      // screenshots of the live controls without walking the TV page.
      .task(id: authState.userState) {
        guard authState.userState == .authorized,
              let id = Int(UserDefaults.standard.string(forKey: "PIRATICPlayChannel") ?? "") else { return }
        do {
          let channels = try await AppContext.shared.contentService.fetchTVChannels()
          guard let channel = channels.first(where: { $0.id == id }) else { return }
          navigation.push(.livePlayer(channel, token: UUID()))
        } catch {
          Logger.app.error("PIRATICPlayChannel: \(error)")
        }
      }
#endif
      // Register a readable device identity + advertise HEVC/4K/HDR once per device
      // record, so the kino.pub Devices list isn't "unknown / unknown" and streams match
      // what AVPlayer can open. Launches and extra windows send nothing (see
      // DeviceProfileRegistry).
      .task(id: authState.userState) {
        guard authState.userState == .authorized else { return }
        await AppContext.shared.deviceService.syncDeviceProfile()
        // The nearest kino.pub server for the IP's country (Settings › Network «Автоматически»).
        ServerLocationAuto.applyOnLaunch()
      }
#if os(macOS)
      .sizeIndependentOfContent(minimum: WindowSize.macos)
      .listedInWindowMenu()
#endif
  }

#if os(macOS)
  private func titleRoot(request: TitleWindowRequest, navigation: NavigationState) -> some View {
    configuredRoot(RootView(titleRequest: request), navigation: navigation)
      .navigationTitle(request.knownItem?.title ?? "")
      .handlesExternalEvents(preferring: [], allowing: [])
      .sizeIndependentOfContent(minimum: WindowSize.macos)
      .listedInWindowMenu(fallbackTitle: request.knownItem?.title)
  }
#endif
}

#if os(macOS)
/// Owns one `NavigationState` per library `WindowGroup` instance (window or tab).
private struct MacLibraryNavigationHost<Content: View>: View {
  @State private var navigationState = NavigationState()
  @ViewBuilder var content: (NavigationState) -> Content

  var body: some View {
    content(navigationState)
  }
}

enum SettingsWindow {
  static let id = "settings"
}

enum AboutWindow {
  static let licensesID = "licenses"
  static let whatsNewID = "whats-new"
}

private struct AboutCommands: Commands {
  @Environment(\.openWindow) private var openWindow

  var body: some Commands {
    CommandGroup(replacing: .appInfo) {
      Button("About Piratic") { MacAboutPanel.show() }
    }
    CommandGroup(after: .help) {
      Divider()
      Button("What's new") { openWindow(id: AboutWindow.whatsNewID) }
      Button("Licenses") { openWindow(id: AboutWindow.licensesID) }
    }
  }
}

/// The View menu's list-arrangement items. Only Recently Watched has anything to
/// arrange, so they appear there and nowhere else: on Home and other multi-section
/// pages they did nothing, and Sasha wanted them gone rather than greyed (2026-12-02).
/// Both are plain check items, no submenus (Sasha, 2026-12-02).
private struct ListArrangementCommands: Commands {
  @AppStorage(HistoryGrouping.storageKey) private var grouping: String = HistoryGrouping.none.rawValue
  @AppStorage(HistorySectioning.storageKey) private var sectioning: String = HistorySectioning.byDate.rawValue
  @FocusedValue(\.showsListArrangement) private var showsArrangement: Bool?

  var body: some Commands {
    // No Divider of our own: the system already closes the (empty) toolbar group with one.
    CommandGroup(after: .toolbar) {
      if showsArrangement == true {
        Toggle("Combine Shows", isOn: HistoryGrouping.combinesShows($grouping))
        Toggle("Group By Date", isOn: HistorySectioning.groupsByDate($sectioning))
      }
    }
  }
}

/// View › Live Channel Controls: how the Mac's own live controls show what is on — UHF's
/// description over the bar, the Mac player's popovers, or the iPad player's tabs. A choice
/// to switch while a channel plays and compare (Sasha, 2026-12-02).
private struct LiveControlsStyleCommands: Commands {
  @AppStorage(MacLiveControlsStyle.storageKey) private var style = MacLiveControlsStyle.standard
  @AppStorage(MacLiveControlsStyle.splitBarKey) private var splitBar = false
  @AppStorage(MacLiveControlsStyle.timeBackingKey) private var timeBacking = false
  @AppStorage(MacLiveControlsStyle.channelLogoKey) private var channelLogo = false
  @AppStorage(MacLiveInfoStyle.storageKey) private var infoStyle = MacLiveInfoStyle.standard
  @Environment(\.openWindow) private var openWindow

  /// Player: how a channel's controls look, and the window that tunes their numbers
  /// over a playing channel (Sasha, 2026-12-02).
  var body: some Commands {
    CommandMenu("Player".localized) {
      Picker("Live Channel Controls".localized, selection: $style) {
        ForEach(MacLiveControlsStyle.allCases) { Text($0.title).tag($0) }
      }
      Picker("Info_Style_Menu".localized, selection: $infoStyle) {
        ForEach(MacLiveInfoStyle.allCases) { Text($0.title).tag($0) }
      }
      Toggle("Split Bar by Programme".localized, isOn: $splitBar)
      Toggle("Backing Under Time".localized, isOn: $timeBacking)
      Toggle("Channel Logo".localized, isOn: $channelLogo)
      Divider()
      Button("Customize Controls…".localized) {
        openWindow(id: MacLiveTuningView.windowID)
      }
    }
  }
}

private struct SettingsCommands: Commands {
  @Environment(\.openWindow) private var openWindow

  var body: some Commands {
    CommandGroup(replacing: .appSettings) {
      Button("Settings…") {
        openWindow(id: SettingsWindow.id)
      }
      .keyboardShortcut(",", modifiers: .command)
    }
  }
}

#if DEBUG
private struct UILabCommands: Commands {
  @Environment(\.openWindow) private var openWindow
  @AppStorage(HistoryCardLayout.storageKey) private var historyCardLayout: String = HistoryCardLayout.landscape.rawValue

  var body: some Commands {
    // Window menu — next to Settings / About style utility windows.
    CommandGroup(after: .windowArrangement) {
      Divider()
      Button("UI Lab — Navigation Split") {
        openWindow(id: UILabWindow.id, value: UILabChrome.navigationSplit)
      }
      Button("UI Lab — Adaptable Sidebar") {
        openWindow(id: UILabWindow.id, value: UILabChrome.adaptableSidebar)
      }
      Divider()
      // Landscape vs poster tiles in history. An experiment, not a shipped option: it
      // is named after one screen and there is no general list/cards choice behind it
      // yet, so it stays out of the View menu until there is.
      Picker("History Tiles (experiment)", selection: $historyCardLayout) {
        ForEach(HistoryCardLayout.allCases) { layout in
          Text(LocalizedStringKey(layout.titleKey)).tag(layout.rawValue)
        }
      }
      .pickerStyle(.inline)
    }
  }
}
#endif
#endif

/// Appearance at the app root.
///
/// User Theme (Settings › Appearance) is applied by `piraticAppearancePreference()`.
/// tvOS must **not** get `.preferredColorScheme(nil)` for System — that still pinned
/// Dark on the simulator (hig could not get Light); System means omitting the
/// modifier. DEBUG `-PIRATICForceColorScheme light|dark` still wins over the
/// preference (`simctl ui appearance` unsupported). What is drawn over a picture
/// forces itself dark, the way the Apple TV app does.
enum LaunchAppearance {
#if DEBUG
  static var forcedColorScheme: ColorScheme? {
    let raw = UserDefaults.standard.string(forKey: "PIRATICForceColorScheme")
      ?? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-PIRATICForceColorScheme"),
              args.index(after: i) < args.endIndex else { return nil }
        return args[args.index(after: i)]
      }()
    switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "light": return .light
    case "dark": return .dark
    default: return nil
    }
  }
#endif
}

private extension View {
  @ViewBuilder
  func piraticLaunchColorScheme() -> some View {
#if DEBUG
    if let scheme = LaunchAppearance.forcedColorScheme {
      preferredColorScheme(scheme)
    } else {
      self
    }
#else
    self
#endif
  }
}

#if os(macOS)
/// A window's — or a tab's, or a split view column's — size limits are a fixed minimum,
/// never a measurement of the page.
///
/// Performance limitation (Instruments, 2026-11-28, macOS 27.3): with a scene's
/// `windowResizability` the window's `NSHostingView` recomputes its min / max size on every
/// layout pass — `NSHostingView.minSize()` from `layout()` and `updateConstraints()` — and a
/// `.frame(minWidth:minHeight:)` passes that zero-size proposal down to the whole page, scroll
/// content included. Scrolling a title page spent ~20% of the main thread there. The tabs of
/// the Mac `TabView` and the sidebar shell's detail column are hosting views of their own
/// and ask the same question (10% in a trace taken after the window root was wrapped), so
/// each of those roots carries this too.
/// This layout answers the window's size questions itself (the minimum, or whatever the
/// window offers above it) and lays the content out only at the size it really gets.
private struct SizeIndependentOfContent: Layout {
  var minimum: CGSize

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    CGSize(width: max(proposal.width ?? minimum.width, minimum.width),
           height: max(proposal.height ?? minimum.height, minimum.height))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
  }
}

extension View {
  func sizeIndependentOfContent(minimum: CGSize = .zero) -> some View {
    SizeIndependentOfContent(minimum: minimum) { self }
  }
}
#endif

/// `-PIRATICPerfWalk`: a fixed walk through title pages with the main thread's stalls
/// measured from inside the app (`MainThreadStallMeter`), so a change to the title page
/// gets a before/after number without Instruments.
@MainActor
enum PerfWalk {
  static func run(_ raw: String, navigation: NavigationState) async {
    navigation.selectBrowseTab(.home)
#if os(macOS)
    // A fixed size in the screen's corner, behind whatever the person is doing: the same
    // layout every run, and their work stays uncovered.
    if let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
       let screen = window.screen?.visibleFrame {
      window.setFrame(NSRect(x: screen.maxX - 1200, y: screen.minY, width: 1200, height: 760),
                      display: true)
      window.orderBack(nil)
    }
#endif
    // Home's shelves land and settle first; their listings are what a card hands the page.
    try? await Task.sleep(for: .seconds(8))
    var ids = raw == "auto"
      ? ListedItemCache.shared.recentIDs(limit: 5)
      : raw.split(separator: ",").compactMap { Int($0) }
    guard !ids.isEmpty else {
      Logger.app.error("perf walk: no titles")
      return
    }
    ids += ids
    // Pages that are not a title page first, as a yardstick: what any push into this
    // window costs (the shell, the toolbar, the transition) against what the title page adds.
    let steps: [(label: String, route: Route)] =
      [("control history", .history), ("control history", .history),
       ("control collections", .collections), ("control collections", .collections)]
      + ids.map { ("id \($0)", Route.detailsById($0)) }
    // Measured behind the person's windows: without this App Nap coalesced the walk's
    // timers (a 6 s step took 35 s) and the stalls it saw were the nap's.
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .latencyCritical], reason: "PIRATICPerfWalk")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    let meter = MainThreadStallMeter()
    PerfCounters.turnOn()
    var totals: [Double] = []
    for (index, step) in steps.enumerated() {
      _ = PerfCounters.take()
      meter.start()
      let opened = ContinuousClock.now
      navigation.mainRoutes = [step.route]
      try? await Task.sleep(for: .seconds(4))
      let open = meter.stop()
      let counted = PerfCounters.take()
      meter.start()
      navigation.mainRoutes = []
      try? await Task.sleep(for: .seconds(2))
      let back = meter.stop()
      if step.route.detailsItemID != nil { totals.append(open.stalled) }
      Logger.app.notice("perf walk \(index, privacy: .public) \(step.label, privacy: .public) open: \(open.description, privacy: .public) · back: \(back.description, privacy: .public) · \((ContinuousClock.now - opened).description, privacy: .public) · counts: \(counted, privacy: .public)")
    }
    let sorted = totals.sorted()
    Logger.app.notice("perf walk done: stalled per open median \(sorted[sorted.count / 2], privacy: .public) ms, first \(totals[0], privacy: .public) ms, sum \(totals.reduce(0, +), privacy: .public) ms")
  }
}

#if os(macOS)
/// `-PIRATICPerfScroll home|collections[:<group>]`: the page's own scroll view glides down
/// and back up at a steady speed (as a trackpad flick does), then the pointer sweeps over
/// the cards on screen, and each phase logs the frames the display link saw dropped and
/// the main thread's stalls. Driven from inside the app, behind the person's windows: no
/// focus taken, their pointer untouched, no Instruments recording (whose ktrace files fill
/// the disk). `group` is a «Подборки» sidebar row (`kinopub-popular` by default).
@MainActor
enum PerfScroll {
  static func run(_ raw: String, navigation: NavigationState) async {
    let tab: NavigationTabs = raw == "home"
      ? .home
      : .collectionsGroup(raw.hasPrefix("collections:") ? String(raw.dropFirst(12)) : "kinopub-popular")
    navigation.selectBrowseTab(tab)
    // Launched with `open -g` the window comes a moment after the first task runs.
    var mainWindow: NSWindow?
    for _ in 0..<60 where mainWindow == nil {
      mainWindow = NSApp.windows.first { $0.canBecomeMain && $0.contentView != nil }
      if mainWindow == nil { try? await Task.sleep(for: .milliseconds(250)) }
    }
    guard let window = mainWindow, let screen = (window.screen ?? NSScreen.main)?.visibleFrame else {
      Logger.app.error("perf scroll: no window")
      return
    }
    window.setFrame(NSRect(x: screen.maxX - 1200, y: screen.minY, width: 1200, height: 760),
                    display: true)
    window.orderBack(nil)
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .latencyCritical], reason: "PIRATICPerfScroll")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    // The page and its first covers land first.
    try? await Task.sleep(for: .seconds(10))
    PerfCounters.turnOn()
    logCPUDrawnLayers(in: window)
    let meter = MainThreadStallMeter()
    for round in 1...3 {
      guard let scroll = pageScrollView(in: window) else {
        Logger.app.error("perf scroll: no page scroll view")
        return
      }
      for (label, phase) in [("down", Phase.glide(2400)), ("up", .glide(-2400)), ("hover", .sweep)] {
        _ = PerfCounters.take()
        meter.start()
        let frames = await FrameDriver(window: window, scrollView: scroll, phase: phase).run()
        let stalls = meter.stop()
        Logger.app.notice("perf scroll \(round, privacy: .public) \(label, privacy: .public): \(frames, privacy: .public) · \(stalls.description, privacy: .public) · counts: \(PerfCounters.take(), privacy: .public)")
        try? await Task.sleep(for: .seconds(1))
      }
    }
    Logger.app.notice("perf scroll done")
  }

  /// Layers the CPU paints (CoreGraphics drawing into a backing store) rather than the GPU:
  /// each one redraws on the main thread when it changes. Logged by class and size, the
  /// most common first.
  private static func logCPUDrawnLayers(in window: NSWindow) {
    var counts: [String: Int] = [:]
    var places: [String: [String]] = [:]
    let root = window.contentView?.layer
    func walk(_ layer: CALayer, depth: Int) {
      // Hidden pages (other tabs kept alive) are not what this page costs.
      guard !layer.isHidden, layer.opacity > 0 else { return }
      let name = String(describing: type(of: layer))
      if name.contains("Drawing") || name.contains("Paint") {
        let size = layer.bounds.size
        let key = "\(name) \(Int(size.width))x\(Int(size.height))"
        counts[key, default: 0] += 1
        if places[key, default: []].count < 3, let root {
          let origin = layer.convert(CGPoint.zero, to: root)
          places[key, default: []].append("\(Int(origin.x)),\(Int(origin.y))")
        }
      }
      layer.sublayers?.forEach { walk($0, depth: depth + 1) }
    }
    if let layer = window.contentView?.layer { walk(layer, depth: 0) }
    let top = counts.sorted { $0.value > $1.value }.prefix(25)
      .map { "\($0.key) ×\($0.value) at \(places[$0.key, default: []].joined(separator: " "))" }
      .joined(separator: "; ")
    Logger.app.notice("perf scroll layers: \(top, privacy: .public)")
  }

  enum Phase {
    /// Scroll by this many points over `FrameDriver.duration`.
    case glide(CGFloat)
    /// Move the pointer over the visible cards, row by row.
    case sweep
  }

  /// The page's vertical scroll view: the widest one whose content is taller than it.
  private static func pageScrollView(in window: NSWindow) -> NSScrollView? {
    var found: [NSScrollView] = []
    func walk(_ view: NSView) {
      if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor,
         let document = scroll.documentView,
         document.frame.height > scroll.contentView.bounds.height + 200 {
        found.append(scroll)
      }
      view.subviews.forEach(walk)
    }
    if let root = window.contentView { walk(root) }
    return found.max { $0.frame.width < $1.frame.width }
  }

  /// One phase, a frame at a time on the window's display link: moves the scroll view or
  /// the pointer, and counts frames that came late.
  @MainActor
  final class FrameDriver: NSObject {
    static let duration: Double = 2.5
    private let window: NSWindow
    private let scrollView: NSScrollView
    private let phase: Phase
    private var link: CADisplayLink?
    private var started: CFTimeInterval?
    private var last: CFTimeInterval?
    private var startY: CGFloat = 0
    private var frames = 0
    private var dropped = 0
    private var worst: Double = 0
    private var done: CheckedContinuation<String, Never>?

    init(window: NSWindow, scrollView: NSScrollView, phase: Phase) {
      self.window = window
      self.scrollView = scrollView
      self.phase = phase
    }

    func run() async -> String {
      startY = scrollView.contentView.bounds.origin.y
      return await withCheckedContinuation { continuation in
        done = continuation
        let link = window.contentView?.displayLink(target: self, selector: #selector(tick(_:)))
        self.link = link
        link?.add(to: .main, forMode: .common)
      }
    }

    @objc private func tick(_ link: CADisplayLink) {
      let now = link.timestamp
      let interval = link.targetTimestamp - link.timestamp
      if let last, interval > 0 {
        let gap = now - last
        frames += 1
        let late = Int((gap / interval).rounded()) - 1
        if late > 0 { dropped += late }
        worst = max(worst, gap * 1000)
      }
      last = now
      let start = started ?? now
      started = start
      let progress = min(1, (now - start) / Self.duration)
      switch phase {
      case .glide(let distance):
        let clip = scrollView.contentView
        let maxY = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
        let y = min(maxY, max(0, startY + distance * progress))
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
      case .sweep:
        // Three passes left to right across the visible part of the page, top to bottom.
        let visible = scrollView.convert(scrollView.contentView.frame, to: nil)
        let pass = min(2, Int(progress * 3))
        let along = progress * 3 - Double(pass)
        let point = NSPoint(x: visible.minX + 20 + (visible.width - 40) * along,
                            y: visible.maxY - visible.height * (Double(pass) + 0.5) / 3)
        // Through the window server to this process, as a real pointer move arrives:
        // events handed to the window or the hosting view directly never reached
        // SwiftUI's hover (measured 2026-12-11). The person's own pointer does not move.
        let flipped = window.convertPoint(toScreen: point)
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: flipped.x, y: screenHeight - flipped.y),
                mouseButton: .left)?
          .postToPid(ProcessInfo.processInfo.processIdentifier)
      }
      guard progress >= 1 else { return }
      link.invalidate()
      self.link = nil
      done?.resume(returning: String(format: "frames %d, dropped %d, worst %.0f ms",
                                     frames, dropped, worst))
      done = nil
    }
  }
}
#endif
