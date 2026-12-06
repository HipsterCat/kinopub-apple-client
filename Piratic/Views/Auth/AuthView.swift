import SwiftUI
import PiraticUI

/// kino.pub device activation: the shared code sign-in screen (`DeviceCodeSignInView`,
/// also Trakt's and Plex's) over a static material backdrop.
///
/// Opened on request (`SourceConnection`) and closable: the app browses without kino.pub
/// since its account was banned (Sasha, 2026-12-03), so nothing waits behind this screen.
/// Closing it ends the poll loop with the view (`.task`).
struct AuthView: View {

  @StateObject var model: AuthModel
  @Environment(\.scenePhase) private var scenePhase
  private let onClose: (() -> Void)?

  init(model: @autoclosure @escaping () -> AuthModel, onClose: (() -> Void)? = nil) {
    _model = StateObject(wrappedValue: model())
    self.onClose = onClose
  }

  var body: some View {
    ZStack {
#if !os(macOS)
      // Static backdrop, not the live app behind glass: the catalog underneath used to blink
      // through the blur every time a poster or the hero swapped. The Mac's sheet brings
      // its own background.
      Color.Piratic.background
        .ignoresSafeArea()
      Rectangle()
        .fill(.ultraThinMaterial)
        .ignoresSafeArea()
#endif

      DeviceCodeSignInView(
        title: "Auth_CodeActivationTitle".localized,
        message: "Auth_CodeActivationText".localized,
        activateTitle: "Auth_Activate".localized,
        state: DeviceCodeSignInState(
          code: model.deviceCode,
          displayURL: model.verificationURL,
          validRange: model.codeValidRange,
          isExpired: model.isExpired,
          errorMessage: model.errorMessage,
          isBusy: model.isRefreshing
        ),
        // kino.pub device codes are five characters.
        placeholderTiles: 5,
        shareURL: model.shareURL,
        shareMessage: model.shareMessage,
        actions: .init(
          copy: { model.copyCode() },
          activate: { model.activate() },
          newCode: { Task { await model.requestNewCode() } },
          retry: { Task { await model.retry() } },
          ringRanOut: { model.checkExpiration() },
          close: onClose
        )
      ) {
        // kino.pub's mark: this is kino.pub's sign-in, not the app's (Sasha, 2026-12-01).
        DeviceCodeSignInLogo(image: ProviderMark.image(named: "kinopub_big_color") ?? Image("piratic_icon"))
      }
    }
    .hudToast($model.hudToast)
    .task {
      await model.run()
    }
    .onChange(of: scenePhase) { _, phase in
      switch phase {
      case .background:
        model.handleDidEnterBackground()
      case .active:
        Task {
          await model.handleDidBecomeActive()
        }
      case .inactive:
        break
      @unknown default:
        break
      }
    }
  }
}

#if !os(tvOS)
/// Home's offer to connect a source while none is (Sasha, 2026-12-03: Home right away,
/// with a card that can be put away, not a chooser in front of it). «Позже» puts it away
/// for good: Settings › Profile keeps the way in. tvOS has the same as a row of chips
/// (`MainView.sourceConnectSection`).
struct SourceConnectCard: View {
  @AppStorage(SourceConnection.cardDismissedKey) private var isDismissed = false

  var body: some View {
    if !isDismissed {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) {
          mark
          message
          Spacer(minLength: 12)
          buttons
        }
        VStack(alignment: .leading, spacing: 14) {
          HStack(alignment: .top, spacing: 14) {
            mark
            message
          }
          buttons
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.fill.quaternary, in: .rect(cornerRadius: 16))
      .transition(.opacity)
    }
  }

  private var mark: some View {
    (ProviderMark.image(named: "kinopub_big_color") ?? Image("piratic_icon"))
      .resizable()
      .scaledToFit()
      .frame(width: 44, height: 44)
      .accessibilityHidden(true)
  }

  private var message: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text("Source_ConnectTitle")
        .font(.headline)
      Text("Source_ConnectMessage")
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var buttons: some View {
    HStack(spacing: 10) {
      Button { SourceConnection.shared.connectKinoPub() } label: {
        Text("Source_ConnectKinoPub").modifier(SourcePrimaryLabel())
      }
      .modifier(SourcePrimaryButton())
      Button("Source_Later") {
        withAnimation(.easeOut(duration: 0.2)) { isDismissed = true }
      }
      .buttonStyle(.bordered)
    }
    .fixedSize()
  }
}
#endif

/// A section that is kino.pub's alone (its catalogue, bookmarks, history…) while no
/// kino.pub account is connected: what it needs and the way to connect, instead of a
/// skeleton that never fills.
struct KinoPubRequiredView: View {
  var body: some View {
    ContentUnavailableView {
      Label("Source_RequiredTitle", systemImage: "link")
    } description: {
      Text("Source_RequiredMessage")
    } actions: {
      // Tinted glass, black in the light appearance and white in the dark (Sasha,
      // 2026-12-06): plain `.glass` took the app's `.primary` accent and drew the same
      // flat dark capsule as `.bordered`. The Mac uses the sign-in screen's Activate
      // capsule, so the two connect buttons look alike.
      ConnectKinoPubButton()
    }
    // The whole page, so it sits in the middle of it — not in the corner of a stack that
    // hugs its content (Mac, 2026-12-05).
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct ConnectKinoPubButton: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Button { SourceConnection.shared.connectKinoPub() } label: {
      Text("Source_ConnectKinoPub")
#if os(macOS)
        .modifier(SignInGlassCapsule(tint: colorScheme == .dark ? .white : .black))
#elseif !os(tvOS)
        .modifier(SourcePrimaryLabel())
#endif
    }
#if os(macOS)
    .buttonStyle(.plain)
#elseif !os(tvOS)
    .buttonStyle(.glassProminent)
    .tint(colorScheme == .dark ? Color.white : Color.black)
    .buttonBorderShape(.capsule)
    .controlSize(.large)
#endif
  }
}

/// The app's accent is `.primary` (black / white), so a prominent button tinted with it
/// drew its white label on a white capsule in the dark appearance (simulator, 2026-12-03),
/// as the sign-in screen's did (`DeviceCodeSignInView.primaryButton`). Tinted and
/// labelled by hand, the opposite way round.
private struct SourcePrimaryButton: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
#if os(tvOS)
    content
#else
    content
      .buttonStyle(.borderedProminent)
      .tint(colorScheme == .dark ? Color.white : Color.black)
#endif
  }
}

private struct SourcePrimaryLabel: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
#if os(tvOS)
    content
#else
    content.foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
#endif
  }
}

extension View {
  /// Shows `KinoPubRequiredView` in place of a kino.pub-only section while signed out.
  /// `required: false` leaves a section that works without it (Downloads) as it is.
  func requiresKinoPub(_ required: Bool = true) -> some View {
    modifier(KinoPubRequiredModifier(required: required))
  }
}

private struct KinoPubRequiredModifier: ViewModifier {
  let required: Bool
  @EnvironmentObject private var authState: AuthState

  func body(content: Content) -> some View {
    if !required || authState.phase == .signedIn {
      content
    } else {
      KinoPubRequiredView()
    }
  }
}
