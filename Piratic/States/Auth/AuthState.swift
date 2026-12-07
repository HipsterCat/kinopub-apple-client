import Foundation
import KinoPubBackend
import PiraticLogging
import OSLog
import Observation

/// Represents the state of the user's authentication.
enum UserState {
  case unauthorized
  case authorized
}

/// Gate for the root UI.
///
/// A Keychain token is enough to mount Tabs immediately (`signedIn`). Refresh /
/// validation runs in the background; only a real grant rejection drops to
/// `signedOut`. Product decision, 2026-10-01 — do not reintroduce a blocking
/// splash that waits on `refreshToken`.
enum AuthPhase: Equatable {
  /// No usable session — device-activation screen.
  case signedOut
  /// Keychain had a token (or activation / refresh just succeeded).
  case signedIn
}

/// Outcome of one refresh attempt. Shared waiters (launch, proactive timer, content
/// 401 recovery) all see the same result.
private enum TokenRefreshOutcome {
  /// New access token is in the Keychain.
  case succeeded
  /// Network blip / timeout / cancelled — keep the session, retry later.
  case transientFailure
  /// Backend rejected the grant — session is over.
  case fatalRejection
}

/// A class that manages the authentication state of the user.
@MainActor
final class AuthState: ObservableObject, UnauthorizedRequestRecovering {
  /// Refresh this far before `expires_in` elapses so content requests never race the clock.
  private static let refreshSkew: TimeInterval = 90

  @Published private(set) var phase: AuthPhase
  @Published var userState: UserState
  /// Back-compat for call sites that still read the flag; mirrors `phase == .signedOut`.
  @Published var shouldShowAuthentication: Bool
  /// True when this session began by exchanging a device code rather than by reviving a
  /// Keychain token — a new kino.pub device record, which gets the profile once.
  @Published private(set) var didActivateDevice = false

  private var authService: AuthorizationService
  private var accessTokenService: AccessTokenService
  private var refreshRetryTask: Task<Void, Never>?
  private var proactiveRefreshTask: Task<Void, Never>?
  private var refreshRetryAttempt = 0
  /// When the last refresh went through. A content 401 within `refreshCooldown` of it is
  /// not about the token (the new one is a minute old), so it does not refresh again:
  /// each 401 starting a refresh was the cascade that went refresh → 401 → refresh.
  private var lastRefreshSucceededAt: Date?
  private static let refreshCooldown: TimeInterval = 60

  private var refreshedJustNow: Bool {
    guard let lastRefreshSucceededAt else { return false }
    return Date().timeIntervalSince(lastRefreshSucceededAt) < Self.refreshCooldown
  }
  /// One in-flight refresh shared by launch, proactive timer and every content 401.
  /// Concurrent callers await the same task instead of no-op'ing on `isRefreshing`.
  private var refreshTask: Task<TokenRefreshOutcome, Never>?
  /// Set when a refresh was cut off mid-flight. **The next rejection cannot be trusted
  /// after one of those:** the cancelled request may well have reached kino.pub and
  /// rotated the refresh token there, in which case the following attempt presents a
  /// token the server has already retired and gets a 400 that says nothing about the
  /// session.
  private var lastRefreshWasCancelled = false
  /// Root `.task` re-fires when the hierarchy churns. Bootstrap runs once per
  /// signed-in stretch; later expiry is the proactive timer + 401 recovery.
  private var didBootstrap = false

  private static let lastUsernameKey = "KinoPub.lastSignedInUsername"
  private static let pendingPreviousUsernameKey = "KinoPub.pendingPreviousUsername"

  /// A sign-in after a lost session has not yet checked whose account it is: queued
  /// watch marks wait, they may be the previous viewer's (`WatchMarkOutbox.clear`).
  /// In memory, not the stored marker: a session adopted from the Keychain never
  /// reconciles, and a stored marker would hold the queue for good.
  private(set) static var isReconcilingAccount = false

  /// Initializes the `AuthState` with the provided services.
  /// - Parameters:
  ///   - authService: The authorization service used for authentication.
  ///   - accessTokenService: The access token service used for managing access tokens.
  ///   - handlesAppWideAuthEvents: `true` only for the app's own `AuthState`. The 401 /
  ///     session-invalidated notifications and `UnauthorizedRequestRecovery.shared` are
  ///     process-wide: every other instance (previews, fixtures, unit tests) that joined
  ///     them heard the host app's real 401s — a test's state flipped to signed out — and
  ///     the last one created took the API client's recovery away from the app's.
  init(authService: AuthorizationService,
       accessTokenService: AccessTokenService,
       handlesAppWideAuthEvents: Bool = false) {
    self.authService = authService
    self.accessTokenService = accessTokenService
    // Optimistic: a Keychain token is enough to show the shell and cached shelves.
    // Refresh runs by expiry (and on content 401); only a fatal grant rejection
    // sends the user to activation.
    let hasToken = (accessTokenService.token() as AccessToken?) != nil
    if hasToken {
      self.phase = .signedIn
      self.userState = .authorized
      self.shouldShowAuthentication = false
    } else {
      self.phase = .signedOut
      self.userState = .unauthorized
      self.shouldShowAuthentication = true
    }

    guard handlesAppWideAuthEvents else { return }

    // Content 401 → refresh. Prefer the API client's awaitable recovery (retry the
    // failed request); this notification is the belt for anything that bypasses it.
    NotificationCenter.default.addObserver(
      forName: .piraticUnauthorizedResponse, object: nil, queue: .main
    ) { [weak self] _ in
      // Posted on `.main` (queue above), so this is already the main actor; staying
      // synchronous keeps the reaction in the same turn as the failed request.
      MainActor.assumeIsolated {
        self?.handleUnauthorizedResponse()
      }
    }

    // Content `user_banned` / refused grant → device-code auth. Personal caches stay.
    NotificationCenter.default.addObserver(
      forName: .piraticSessionInvalidated, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.handleSessionInvalidated(reason: "content auth rejection")
      }
    }

    UnauthorizedRequestRecovery.shared.recoverer = self
  }

  /// Checks the authentication state of the user.
  func check() async {
    Logger.app.debug("Start auth state checking...")
    guard let _: AccessToken = accessTokenService.token() else {
      markSignedOut(reason: "no token")
      return
    }

    if phase != .signedIn {
      phase = .signedIn
      userState = .authorized
      shouldShowAuthentication = false
    }

    // Hierarchy churn re-fires root `.task` — do not rotate the refresh token again.
    guard !didBootstrap else { return }
    didBootstrap = true

    // Refresh when the access token is already near expiry (or we have no clock yet).
    // Otherwise just arm the timer — no need to hit oauth on every cold launch.
    if accessTokenService.isAccessTokenExpiring(within: Self.refreshSkew) {
      _ = await refreshAccessToken()
    } else {
      scheduleProactiveRefresh()
    }
  }

  /// Adopts a token that arrived in Keychain (for example via iCloud Keychain sync from
  /// another Apple device) while this device was waiting on the activation screen.
  @discardableResult
  func adoptKeychainTokenIfPresent() -> Bool {
    guard phase != .signedIn else { return true }
    guard let _: AccessToken = accessTokenService.token() else { return false }
    markSignedIn(activated: false)
    return true
  }

  /// Device-activation screen got a token — enter the app. `activated` separates that
  /// from a token refresh, which reaches the same state without being a new device.
  /// `keepsRetryBackoff`: a transient refresh failure keeps the session but not the
  /// streak's reset, or every retry would wait the first 10 s again.
  func markSignedIn(activated: Bool = false, keepsRetryBackoff: Bool = false) {
    refreshRetryTask?.cancel()
    refreshRetryTask = nil
    if !keepsRetryBackoff { refreshRetryAttempt = 0 }
    if activated {
      didActivateDevice = true
      // A device code makes a new kino.pub device record: it gets the profile once.
      // Before `userState` flips, which is what starts the registration.
      DeviceProfileRegistry.reset()
      didBootstrap = true
      // Device-code success after a ban / forced sign-out: wipe personal data only when
      // the new account is not the one we had.
      Task { await self.reconcileAccountAfterInteractiveSignIn() }
    }
    phase = .signedIn
    userState = .authorized
    shouldShowAuthentication = false
    Logger.app.debug("Auth state: authorized")
    scheduleProactiveRefresh()
  }

  /// Remembers the signed-in username whenever `/v1/user` answers, so a later ban can
  /// tell same-person re-auth apart from an account switch.
  func rememberSignedInUsername(_ username: String) {
    let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    UserDefaults.standard.set(trimmed, forKey: Self.lastUsernameKey)
  }

  /// Opens device-code auth (macOS sheet / iOS·tvOS AuthView) without wiping title paint
  /// or personal caches. Idempotent while already signed out.
  func requestReauthentication(reason: String = "requested") {
    handleSessionInvalidated(reason: reason)
  }

  /// APIClient calls this after a content 401. Refresh once (shared), then tell the
  /// client whether to retry the original request with a new Bearer token.
  func recoverFromUnauthorized() async -> Bool {
    guard phase == .signedIn else { return false }
    guard let _: AccessToken = accessTokenService.token() else {
      markSignedOut(reason: "401 with empty keychain")
      return false
    }
    // Refreshed a moment ago: the request most likely went out with the token that
    // refresh replaced. Retry it once with the current one, without refreshing again.
    if refreshedJustNow, refreshTask == nil {
      Logger.app.info("Content endpoint answered 401 right after a refresh — retrying with the new token")
      return true
    }
    Logger.app.info("Content endpoint answered 401 — refreshing the token")
    switch await refreshAccessToken() {
    case .succeeded:
      return true
    case .transientFailure, .fatalRejection:
      return false
    }
  }

  /// Fire-and-forget path for the notification plugin. Same shared refresh; no retry
  /// of the original request here — that is `recoverFromUnauthorized`'s job.
  private func handleUnauthorizedResponse() {
    guard phase == .signedIn else { return }
    guard refreshTask == nil, !refreshedJustNow else { return }
    guard let _: AccessToken = accessTokenService.token() else {
      markSignedOut(reason: "401 with empty keychain")
      return
    }
    Logger.app.info("Content endpoint answered 401 — refreshing the token")
    Task { _ = await refreshAccessToken() }
  }

  /// One shared refresh. Concurrent callers await the same task.
  @discardableResult
  private func refreshAccessToken() async -> TokenRefreshOutcome {
    if let refreshTask {
      return await refreshTask.value
    }
    let task = Task { await self.performRefresh() }
    refreshTask = task
    let outcome = await task.value
    refreshTask = nil
    return outcome
  }

  private func performRefresh() async -> TokenRefreshOutcome {
    Logger.app.debug("Refreshing token...")
    do {
      // kino.pub rotates the refresh token on every call, so once a refresh has
      // started it must run to completion: a SwiftUI `.task` dying mid-request used
      // to cancel the URLSession task *after* the server had already rotated, the
      // new token never reached the Keychain, and the next refresh presented the
      // retired one → 400 → forced logout out of nowhere. The unstructured task is
      // not a child of the caller, so the caller's cancellation cannot reach the
      // request, and awaiting `value` is not itself cancellable.
      let job = Task { try await authService.refreshToken() }
      try await job.value
      lastRefreshWasCancelled = false
      lastRefreshSucceededAt = Date()
      markSignedIn()
      return .succeeded
    } catch let error as APIClientError where error.isFatalAuthError && !lastRefreshWasCancelled {
      // The backend explicitly rejected the refresh token — only now is the session
      // really over. Clear Keychain so the next launch does not revive a dead token.
      // Personal caches stay until a different account device-codes in.
      refreshRetryTask?.cancel()
      refreshRetryTask = nil
      proactiveRefreshTask?.cancel()
      proactiveRefreshTask = nil
      rememberPreviousUsernameForReauth()
      authService.logout(userInitiated: false)
      // Another device's newer token reached the Keychain while we were refused: that
      // session is alive, so this was the rotation race, not the end of it.
      if let _: AccessToken = accessTokenService.token() {
        Logger.app.info("Refresh refused, but the Keychain holds another device's newer token — adopting it")
        markSignedIn()
        return .succeeded
      }
      markSignedOut(reason: "refresh rejected")
      return .fatalRejection
    } catch let error as APIClientError where error.isFatalAuthError {
      // Rejected, but right after a cancelled attempt — one grace round rather than
      // throwing the viewer at the activation screen on our own race.
      Logger.app.warning("Refresh rejected right after a cancelled one — keeping the session for one retry")
      lastRefreshWasCancelled = false
      markSignedIn(keepsRetryBackoff: true)
      scheduleRefreshRetry()
      return .transientFailure
    } catch {
      // Timeout / offline / unreachable host: keep the session. The Keychain token
      // may still be valid and every screen has its own error state — logging out
      // over a network hiccup just throws the user at the activation code screen.
      lastRefreshWasCancelled = Self.wasCancelled(error)
      Logger.app.warning("Token refresh failed transiently, keeping the session: \(error)")
      markSignedIn(keepsRetryBackoff: true)
      scheduleRefreshRetry()
      return .transientFailure
    }
  }

  /// A cancellation anywhere in the chain — the wrapper carries the `URLError` underneath.
  private static func wasCancelled(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    var stack: [NSError] = [error as NSError]
    while let next = stack.popLast() {
      if next.domain == NSURLErrorDomain, next.code == NSURLErrorCancelled { return true }
      stack.append(contentsOf: next.underlyingErrors.map { $0 as NSError })
    }
    return false
  }

  /// Retries a failed refresh with backoff (10 s → 20 s → 40 s → … capped at 10 min, a
  /// little jitter on each) so a network blip at launch resolves itself once
  /// connectivity returns, without several devices asking in step (2026-12-03: gentler,
  /// not fewer — Sasha).
  private func scheduleRefreshRetry() {
    refreshRetryTask?.cancel()
    let delay = min(10 * pow(2.0, Double(refreshRetryAttempt)), 600) * Double.random(in: 0.8...1.2)
    refreshRetryAttempt += 1
    refreshRetryTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled, let self else { return }
      _ = await self.refreshAccessToken()
    }
  }

  /// Refresh shortly before the access token expires, using the clock we wrote on `set`.
  private func scheduleProactiveRefresh() {
    proactiveRefreshTask?.cancel()
    guard phase == .signedIn else { return }
    guard let expiresAt = accessTokenService.accessTokenExpiresAt else {
      // No clock (legacy Keychain entry) — refresh on the next bootstrap / 401 path.
      return
    }
    let delay = expiresAt.timeIntervalSinceNow - Self.refreshSkew
    if delay <= 0 {
      Task { _ = await refreshAccessToken() }
      return
    }
    Logger.app.debug("Scheduling proactive token refresh in \(Int(delay))s")
    proactiveRefreshTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled, let self else { return }
      _ = await self.refreshAccessToken()
    }
  }

  /// Logs out the user.
  func logout() {
    refreshRetryTask?.cancel()
    refreshRetryTask = nil
    proactiveRefreshTask?.cancel()
    proactiveRefreshTask = nil
    UserDefaults.standard.removeObject(forKey: Self.pendingPreviousUsernameKey)
    authService.logout()
    markSignedOut(reason: "logout")
  }

  private func handleSessionInvalidated(reason: String) {
    guard phase == .signedIn else { return }
    refreshRetryTask?.cancel()
    refreshRetryTask = nil
    proactiveRefreshTask?.cancel()
    proactiveRefreshTask = nil
    rememberPreviousUsernameForReauth()
    authService.logout(userInitiated: false)
    markSignedOut(reason: reason)
  }

  private func rememberPreviousUsernameForReauth() {
    let username = UserDefaults.standard.string(forKey: Self.lastUsernameKey)
      ?? UserProfileCache.shared.loadUser()?.username
    let trimmed = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !trimmed.isEmpty else { return }
    UserDefaults.standard.set(trimmed, forKey: Self.pendingPreviousUsernameKey)
  }

  /// After device-code auth: clear bookmarks / CW / history only when the username
  /// changed. Same person after a ban lift keeps their local personal data.
  private func reconcileAccountAfterInteractiveSignIn() async {
    let previous = UserDefaults.standard.string(forKey: Self.pendingPreviousUsernameKey)
    // Until the account is known, `isReconcilingAccount` holds the outbox.
    Self.isReconcilingAccount = previous != nil
    defer {
      UserDefaults.standard.removeObject(forKey: Self.pendingPreviousUsernameKey)
      Self.isReconcilingAccount = false
    }
    do {
      let user = try await AppContext.shared.userService.fetchUserData()
      // The previous account's caches go before the new profile is written: clearing
      // after `save` wiped the profile that had just been stored.
      if let previous {
        let prior = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = user.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prior.isEmpty, !next.isEmpty, prior.caseInsensitiveCompare(next) != .orderedSame {
          Logger.app.info("Signed in as a different account (\(prior) → \(next)) — clearing personal caches")
          authService.clearPersonalSessionData()
          await WatchMarkOutbox.shared.clear()
        }
      }
      UserProfileStore.shared.save(user)
      rememberSignedInUsername(user.username)
    } catch {
      Logger.app.warning("Could not reconcile account after sign-in: \(error)")
      // Whose account this is stays unknown: the queued positions may be another
      // viewer's, and losing a few resume points beats writing them into it.
      if previous != nil { await WatchMarkOutbox.shared.clear() }
    }
  }

  private func markSignedOut(reason: String) {
    didBootstrap = false
    proactiveRefreshTask?.cancel()
    proactiveRefreshTask = nil
    // Already signed out (a guest launch: `init` saw no token, `check()` runs anyway):
    // no writes. Each `@Published` write fires `objectWillChange` even with the same
    // value, and every view holding this object re-ran its body inside the launch
    // frame — the shell's stacks then warned `NavigationAuthority bound path tried to
    // update multiple times per frame` (Sasha, 2026-12-06). `check()`'s signed-in path
    // has the same guard.
    guard phase != .signedOut || userState != .unauthorized || didActivateDevice
            || !shouldShowAuthentication else {
      Logger.app.debug("Auth state: unauthorized (\(reason)), unchanged")
      return
    }
    if didActivateDevice { didActivateDevice = false }
    phase = .signedOut
    userState = .unauthorized
    Task { await WatchMarkOutbox.shared.stopRunningDrain() }
    shouldShowAuthentication = true
    Logger.app.info("Auth state: unauthorized (\(reason))")
  }
}

/// Opens kino.pub's sign-in where the person asks for it: the connect card on Home,
/// Settings, a section that needs kino.pub. Nothing gates the app on a session any more
/// (Sasha, 2026-12-03: browse without any account, sources connected like integrations).
@MainActor
@Observable
final class SourceConnection {
  static let shared = SourceConnection()
  /// Home's connect card was put away with «Позже» (`SourceConnectCard`, tvOS's chips).
  static let cardDismissedKey = "sourceConnectCardDismissed"

  /// `RootView` presents `AuthView` while this is on; sign-in success or Close turns it off.
  var showsKinoPubSignIn = false

  /// `RootView` presents «Добавить источник» (`AddSourceSheet`) while this is on.
  var showsSourcePicker = false

  func connectKinoPub() { showsKinoPubSignIn = true }
  /// The connect offer (Home's card and banner, the Mac sidebar's «Войти…»): every source,
  /// as Internet Accounts' Add Account (Sasha, 2026-12-05). Apple TV has kino.pub's
  /// code screen only, for now.
  func connect() {
#if os(tvOS)
    connectKinoPub()
#else
    showsSourcePicker = true
#endif
  }
  func dismissKinoPubSignIn() { showsKinoPubSignIn = false }
}
