import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticLogging

struct RootView: View {

  @Environment(\.appContext) var appContext
  @State private var sourceConnection = SourceConnection.shared
  @Environment(\.displayScale) private var displayScale
  @EnvironmentObject var authState: AuthState
  @Environment(NavigationState.self) var navigationState
  /// Off unless switched on in Settings › Advanced › Diagnostics.
  @AppStorage(DiagnosticsSettings.activityOverlayKey) private var showsActivityOverlay = false
#if os(tvOS)
  @AppStorage(DiagnosticsSettings.focusOverlayKey) private var showsFocusOverlay = false
#endif
#if os(macOS)
  @Environment(\.openWindow) private var openWindow
  /// Set only by the explicit standalone title scene; nil is the normal library shell.
  var titleRequest: TitleWindowRequest? = nil
#endif

  var body: some View {
    // Tabs always, signed in or not: the catalogue browses without kino.pub (TMDB lists
    // on Home, title pages by TMDB id) since the app's kino.pub account was banned
    // (Sasha, 2026-12-03). kino.pub's activation is a closable sheet the person opens
    // (`SourceConnection`), not a screen in front of everything.
    //
    // Keychain token → signed in immediately; `authState.check()` refreshes underneath.
    // No full-screen auth spinner — that gate was the hostile cold-launch wait.
    rootContent
      .onAppear { Artwork.rememberDisplayScale() }
      .onChange(of: displayScale) { _, _ in
        Artwork.rememberDisplayScale()
      }
#if os(iOS) || os(visionOS)
      // Window geometry (fold / unfold / Stage Manager) — refresh decode scale.
      .onGeometryChange(for: CGSize.self, of: \.size) { _ in
        Artwork.rememberDisplayScale()
      }
#endif
      .networkActivityOverlay(isEnabled: showsActivityOverlay)
#if os(tvOS)
      .focusDebugOverlay(isEnabled: showsFocusOverlay)
#endif
      .task {
        // Detail and TV-channel fixtures own sign-in themselves. `check()` on a
        // CI simulator with no token would drop the TV fixture back to guest
        // and hide kino.pub's grid.
        if DebugLaunch.detailFixture == nil, !DebugLaunch.tvChannelsFixture {
          await authState.check()
        }
      }
      // The session ended under a playing film (Sasha, 2026-12-01: the activation screen
      // came up and the film played on behind it). kino.pub's streams stop with it; the
      // sign-in is offered once, closable.
      .onChange(of: authState.phase) { old, phase in
        switch phase {
        case .signedOut:
          stopPlaybackForSignIn()
          if old == .signedIn { sourceConnection.connectKinoPub() }
        case .signedIn:
          sourceConnection.dismissKinoPubSignIn()
        }
      }
#if os(tvOS)
      .fullScreenCover(isPresented: signInPresented) { signInView }
#else
      .sheet(isPresented: signInPresented) {
        signInView
#if os(macOS)
          // Width only: the height is the content's (an ideal 560 pt left a wide empty
          // band above and below, Sasha 2026-12-03).
          .frame(width: 440)
#endif
      }
      .sheet(isPresented: $sourceConnection.showsSourcePicker) {
        AddSourceSheet()
      }
#endif
#if os(macOS)
      .onAppear {
        PlaybackWindowState.shared.opener = openWindow
        TitleWindow.opener = openWindow
#if DEBUG
        // `-PIRATICAddSource YES`: the «Добавить источник» sheet at launch, for its checks.
        if UserDefaults.standard.bool(forKey: "PIRATICAddSource") { sourceConnection.showsSourcePicker = true }
#endif
      }
      .onChange(of: navigationState.playerWindowRequestID) { _, requestID in
        guard requestID != nil else { return }
        openWindow(id: PlaybackWindowState.windowID)
      }
#endif
  }

  @ViewBuilder
  private var rootContent: some View {
#if os(tvOS) && DEBUG
    if DetailFixture.isActive {
      DetailFixtureRoot()
    } else if DebugLaunch.libraryFixture {
      LibraryFixtureRoot()
    } else if TVChannelsFixture.isActive {
      TVChannelsFixtureRoot()
    } else if DebugLaunch.menuBackProbe {
      TVPageMenuBackProbeRoot()
    } else if DebugLaunch.searchFixture {
      TVSearchFixtureRoot()
    } else if DebugLaunch.templatesGallery {
      TVPageTemplatesGallery()
    } else {
      phaseContent
    }
#elseif DEBUG
#if os(macOS)
    // A standalone title keeps its requested route even when the library uses a detail
    // fixture; otherwise every new window would show the fixture's unrelated title.
    if titleRequest != nil { phaseContent } else if DetailFixture.isActive { DetailFixtureRoot() } else { phaseContent }
#else
    if DetailFixture.isActive { DetailFixtureRoot() } else { phaseContent }
#endif
#else
    phaseContent
#endif
  }

  @ViewBuilder
  private var phaseContent: some View {
#if os(macOS)
    if let titleRequest {
      MacTitleWindowContent(request: titleRequest)
    } else {
      libraryContent
    }
#else
    libraryContent
#endif
  }

  private var libraryContent: some View {
    TabsNavigationView()
#if os(macOS)
      // Not `allowsHitTesting` here: on the split view it dropped the sidebar's top inset
      // (search under the window's buttons) and never reached the page's own column.
      // The page turns its hit testing off itself (`TabsNavigationView`).
      .environment(\.windowUnderModalSheet, signInPresented.wrappedValue || sourceConnection.showsSourcePicker)
#endif
  }

  /// The model goes in through `AuthView`'s autoclosure, so it is made once per sheet,
  /// not on every evaluation of this view.
  @ViewBuilder
  private var signInView: some View {
    // Every window presents the sheet; one shared model, one code, one poll loop.
    AuthView(model: AuthModel.shared(authService: appContext.authService, authState: authState),
             onClose: { sourceConnection.dismissKinoPubSignIn() })
  }

  /// Open while asked for (`SourceConnection`) and still signed out; the debug launch
  /// argument shows it over a signed-in app.
  private var signInPresented: Binding<Bool> {
    Binding(
      get: {
        DebugLaunch.detailFixture == nil
          && (DebugLaunch.signInPreview
              || (sourceConnection.showsKinoPubSignIn && authState.phase == .signedOut))
      },
      set: { if !$0 { sourceConnection.dismissKinoPubSignIn() } }
    )
  }

  /// Nothing of kino.pub's plays without its session, so the stream is ended — paused, it
  /// would sit loaded with nothing to resume it. On the Mac the player window stays open:
  /// there it pauses, and resumes by hand after signing in again.
  private func stopPlaybackForSignIn() {
    guard let manager = PlaybackSession.shared.currentManager else { return }
#if os(macOS)
    manager.player.pause()
#else
    PlaybackSession.shared.stop(manager)
#endif
  }

}

#if os(macOS)
/// A standalone title window: the requested page is the navigation root, so it has no
/// artificial empty page underneath and no Back button on arrival. Related titles, people
/// and reviews push onto this window's own stack; Play still uses the dedicated player.
private struct MacTitleWindowContent: View {
  let request: TitleWindowRequest
  @Environment(NavigationState.self) private var navigationState

  var body: some View {
    NavigationStack(path: navigationState.path(for: .home)) {
      RouteDestination(route: request.route,
                       linkProvider: AppRoutesLinkProvider(),
                       transitionNamespace: nil)
        .appRouteDestinations(inSharedStack: false)
    }
    .hostsInfoPopups()
    .environment(\.mediaNavigation) { value in
      if let route = value as? Route { navigationState.push(route) }
    }
  }
}
#endif

/// What outstanding network work is waiting for, in words.
///
/// Used to label the old blocking auth splash. Auth no longer gates on refresh
/// (optimistic Keychain launch), but the label still names in-flight families via
/// `NetworkActivity` — useful in previews and anywhere a surface wants the same copy.
///
/// Ships in release. Product decision, 2026-08-16 (label); gate removed 2026-10-01.
struct LaunchStatusLabel: View {
  @StateObject private var activity = NetworkActivity.shared

  var body: some View {
    Text(joined)
      .font(TypeScale.cardMeta)
      .foregroundStyle(Color.Piratic.subtitle)
      .multilineTextAlignment(.center)
      .lineLimit(2)
      .padding(.horizontal, 32)
      // No flicker when one request settles a frame before the next starts, and no
      // layout jump between "nothing registered yet" and the first name.
      .opacity(joined.isEmpty ? 0 : 1)
      .animation(.easeOut(duration: 0.2), value: joined)
  }

  /// Distinct, in the order they started. Three catalogue pages in flight are one thing
  /// the user is waiting for, not three — repeating the name would read as a stutter.
  private var joined: String {
    var seen = Set<String>()
    return activity.inFlight
      .compactMap { seen.insert($0.nameKey).inserted ? $0.nameKey : nil }
      .map { NSLocalizedString($0, comment: "Launch status: what the app is waiting for") }
      .joined(separator: " · ")
  }
}

#if os(macOS)
extension EnvironmentValues {
  /// The window's content is under a sheet that takes it over (kino.pub's sign-in):
  /// the page takes no clicks or hover meanwhile.
  @Entry var windowUnderModalSheet: Bool = false
}
#endif

struct RootView_Previews: PreviewProvider {
  static var previews: some View {
    RootView()
  }
}

#Preview("Launch status") {
  ZStack {
    Color.Piratic.background.ignoresSafeArea()
    LaunchStatusLabel()
  }
  .task {
    _ = NetworkActivity.begin(nameKey: "Activity_Session", detail: "/v1/user")
    _ = NetworkActivity.begin(nameKey: "Activity_History", detail: "/v1/history")
  }
}
