//
//  TraktSignInView.swift
//  Piratic
//
//  Signing in to an account with a code, on every platform: the code is shown here and
//  entered on the service's site on a phone or computer (trakt.tv/activate, plex.tv/link).
//  The sheet closes itself once the service confirms. A sheet on macOS / iOS, presented
//  over Settings on tvOS.
//

import SwiftUI
import PiraticUI

/// Where a code sign-in stands: shared by Trakt's device code and Plex's PIN.
enum AccountSignIn: Equatable {
  case idle
  case requestingCode
  /// Waiting for the viewer to enter `code` at `url` on another device.
  case awaitingUser(code: String, url: URL, expiresAt: Date)
  case failed(String)
}

/// An account the app signs in to with a code entered elsewhere.
@MainActor
protocol AccountSigningIn: AnyObject, Observable {
  var signIn: AccountSignIn { get }
  var isSignedIn: Bool { get }
  func startSignIn()
  func cancelSignIn()
  func signOut()
}

/// Trakt's device code and Plex's PIN on the shared code sign-in screen
/// (`DeviceCodeSignInView`), the one kino.pub's own activation uses.
struct AccountSignInView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  private let account: any AccountSigningIn
  private let title: String
  private let name: String
  private let host: String
  private let mark: Image?
  private let fallbackIcon: Integration?
  private let placeholderTiles: Int
  @State private var hudToast: HudToast?
  /// When the code on screen arrived: the start of the ring.
  @State private var codeShownAt = Date()

  init(integration: Integration) {
    self.account = integration.account ?? TraktAccount.shared
    self.title = integration == .trakt ? "Trakt_SignIn_Title".localized
      : String(format: "Account_SignIn_Title".localized, integration.name)
    self.name = integration.name
    self.host = integration.host
    self.mark = integration.markImage
    self.fallbackIcon = integration
    // Plex PINs are four characters, our Shikimori codes six, Trakt's and Simkl's eight.
    self.placeholderTiles = integration == .plex ? 4 : integration == .shikimori ? 6 : 8
  }

  /// A playback source's account that is no metadata integration (sakh.tv's device code,
  /// from «Добавить источник»).
  init(account: any AccountSigningIn, name: String, host: String, mark: Image?, placeholderTiles: Int) {
    self.account = account
    self.title = String(format: "Account_SignIn_Title".localized, name)
    self.name = name
    self.host = host
    self.mark = mark
    self.fallbackIcon = nil
    self.placeholderTiles = placeholderTiles
  }

  var body: some View {
    DeviceCodeSignInView(
      title: title,
      message: "Account_SignIn_Instructions".localized,
      activateTitle: "Auth_Activate".localized,
      state: state,
      placeholderTiles: placeholderTiles,
      shareURL: awaiting?.url ?? URL(string: "https://\(host)")!,
      shareMessage: String(format: "Account_SignIn_ShareMessage %@ %@ %@".localized,
                           name, state.displayURL, state.code),
      actions: .init(
        copy: copyCode,
        activate: {
          guard let url = awaiting?.url else { return }
          copyCode()
          openURL(url)
        },
        newCode: { account.startSignIn() },
        retry: { account.startSignIn() },
        close: {
          account.cancelSignIn()
          dismiss()
        }
      )
    ) {
      if let mark {
        DeviceCodeSignInLogo(image: mark)
      } else if let fallbackIcon {
        IntegrationIconView(integration: fallbackIcon, size: DeviceCodeSignInLogo.baseSide)
      }
    }
    .hudToast($hudToast)
#if os(macOS)
    .frame(width: 480)
#endif
    .task {
      switch account.signIn {
      case .awaitingUser, .requestingCode: break
      default: account.startSignIn()
      }
    }
    .onChange(of: awaiting?.code, initial: true) { _, _ in
      codeShownAt = Date()
    }
    .onChange(of: account.isSignedIn) { _, signedIn in
      if signedIn { dismiss() }
    }
#if os(tvOS)
    // No cross on Apple TV: Menu closes the page, and stops asking the service.
    .onDisappear {
      if !account.isSignedIn { account.cancelSignIn() }
    }
#endif
  }

  private var awaiting: (code: String, url: URL, expiresAt: Date)? {
    if case .awaitingUser(let code, let url, let expiresAt) = account.signIn {
      return (code, url, expiresAt)
    }
    return nil
  }

  private var state: DeviceCodeSignInState {
    switch account.signIn {
    case .idle, .requestingCode:
      return DeviceCodeSignInState(isBusy: true)
    case .awaitingUser(let code, let url, let expiresAt):
      return DeviceCodeSignInState(
        code: code,
        displayURL: displayHost(url),
        validRange: min(codeShownAt, expiresAt)...expiresAt
      )
    case .failed(let message):
      return DeviceCodeSignInState(errorMessage: message)
    }
  }

  private func copyCode() {
    guard let code = awaiting?.code else { return }
    DeviceCodePasteboard.copy(code)
    hudToast = HudToast(systemImage: "document.on.document.fill", title: "Copied".localized)
  }

  private func displayHost(_ url: URL) -> String {
    let host = url.host()?.replacingOccurrences(of: "www.", with: "") ?? self.host
    let path = url.path()
    return path.isEmpty || path == "/" ? host : host + path
  }
}
