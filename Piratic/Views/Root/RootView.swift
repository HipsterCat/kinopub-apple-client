import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticLogging

struct RootView: View {

  @Environment(\.appContext) var appContext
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
#endif

  var body: some View {
    // Keychain token → Tabs immediately; `authState.check()` refreshes underneath.
    // No full-screen auth spinner — that gate was the hostile cold-launch wait.
    //
    // iOS/tvOS still swap Auth↔Tabs entirely — a live catalog behind the code used to
    // keep loading artwork, and UIKit's TabView asserts when tabs are removed mid-update.
    //
    // macOS keeps the tab shell mounted and presents Auth as a non-dismissible sheet so
    // the window chrome does not jump from a title-less auth layout into the library.
    rootContent
      .onAppear { Artwork.rememberDisplayScale() }
      .onChange(of: displayScale) { _, _ in
        Artwork.rememberDisplayScale()
      }
#if os(iOS)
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
        if DebugLaunch.detailFixture == nil { await authState.check() }
      }
      // The session ended under a playing film (Sasha, 2026-12-01: the activation screen
      // came up and the film played on behind it). Nothing can be watched signed out.
      .onChange(of: authState.phase) { _, phase in
        if phase == .signedOut { stopPlaybackForSignIn() }
      }
#if os(macOS)
      .sheet(isPresented: macAuthSheetPresented) {
        AuthView(model: AuthModel.shared(authService: appContext.authService, authState: authState))
          // Width only: the height is the content's (an ideal 560 pt left a wide empty
          // band above and below, Sasha 2026-12-03).
          .frame(width: 440)
          .interactiveDismissDisabled()
      }
      .onAppear { PlaybackWindowState.shared.opener = openWindow }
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
    if DetailFixture.isActive { DetailFixtureRoot() } else { phaseContent }
#else
    phaseContent
#endif
  }

  @ViewBuilder
  private var phaseContent: some View {
    switch authState.phase {
#if os(macOS)
    case .signedOut, .signedIn:
      TabsNavigationView()
        // Under the activation sheet the window takes no clicks, but SwiftUI hover still
        // reached it: «Подборки» fanned their covers behind the sheet (Sasha, 2026-12-03).
        .allowsHitTesting(authState.phase == .signedIn && !DebugLaunch.signInPreview)
#else
    case .signedOut:
      AuthView(model: AuthModel(authService: appContext.authService, authState: authState))
    case .signedIn:
      if DebugLaunch.signInPreview {
        AuthView(model: AuthModel(authService: appContext.authService, authState: authState))
      } else {
        TabsNavigationView()
      }
#endif
    }
  }

  /// iOS and tvOS swap the whole shell for `AuthView`, player included, so the stream is
  /// ended — paused, it would sit loaded with nothing showing it. On the Mac the player
  /// window stays open beside the sign-in sheet: there it pauses, and resumes by hand.
  private func stopPlaybackForSignIn() {
    guard let manager = PlaybackSession.shared.currentManager else { return }
#if os(macOS)
    manager.player.pause()
#else
    PlaybackSession.shared.stop(manager)
#endif
  }

#if os(macOS)
  /// Sheet stays up for the whole signed-out phase; dismiss is auth success only.
  private var macAuthSheetPresented: Binding<Bool> {
    Binding(
      get: {
        (authState.phase == .signedOut || DebugLaunch.signInPreview)
          && DebugLaunch.detailFixture == nil
      },
      set: { _ in }
    )
  }
#endif
}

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
