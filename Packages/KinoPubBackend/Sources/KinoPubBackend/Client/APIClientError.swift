import Foundation

public enum APIClientError: Error {
  case urlError
  case invalidUrlParams
  case networkError(Error)
  case decodingError(Error)
  /// Non-2xx HTTP response whose body was not a structured `BackendError` envelope.
  case httpStatus(Int, data: Data?)
}

public extension APIClientError {
  /// The credentials were refused: any 400/401 (a token endpoint's rejections are
  /// never transient), or a structured grant/auth error envelope — including codes
  /// we don't know (`.unknown`), which on a token endpoint still mean "rejected".
  /// Transport failures (timeout, offline, cancelled) are never auth rejections.
  var isAuthRejection: Bool {
    switch self {
    case .httpStatus(let code, _):
      return code == 400 || code == 401
    case .networkError(let error):
      guard let backendError = error as? BackendError else { return false }
      switch backendError.errorCode {
      case .invalidGrant, .invalidClient, .unauthorized, .userBanned, .unknown:
        return true
      case .authorizationPending, .slowDown:
        return false
      }
    case .urlError, .invalidUrlParams, .decodingError:
      return false
    }
  }

  /// Hard session death where retrying the same request is useless: the account is
  /// banned, or the grant itself was refused. Callers should present device-code
  /// auth instead of a Try Again loop. Distinct from a mid-session 401 that refresh
  /// may still heal.
  var requiresInteractiveReauthentication: Bool {
    switch self {
    case .httpStatus(let code, _):
      // Bare 401 after recovery already failed — the access token is dead.
      return code == 401
    case .networkError(let error):
      guard let backendError = error as? BackendError else { return false }
      switch backendError.errorCode {
      case .userBanned, .invalidGrant, .invalidClient, .unauthorized:
        return true
      case .unknown(let raw):
        let normalized = raw.lowercased()
        return normalized == "user_banned" || normalized == "access_denied"
      case .authorizationPending, .slowDown:
        return false
      }
    case .urlError, .invalidUrlParams, .decodingError:
      return false
    }
  }

  /// `user_banned` (named case or legacy unknown string).
  var isUserBanned: Bool {
    guard case .networkError(let error) = self,
          let backendError = error as? BackendError else { return false }
    switch backendError.errorCode {
    case .userBanned:
      return true
    case .unknown(let raw):
      return raw.lowercased() == "user_banned"
    default:
      return false
    }
  }
}

public extension APIClientError {
  /// Every host's front answered 502/503/504: kino.pub's backend behind the mirrors is
  /// down or overloaded (2026-12-06: history, watching, bookmarks all 502 everywhere,
  /// some calls slipping through). Worth one gentle retry later, not a hammering.
  var isGatewayFailure: Bool {
    if case .httpStatus(let code, _) = self {
      return APIHostPool.isGatewayFailure(code) || isHostPage
    }
    return false
  }

  /// The host answered with an HTML page (or other non-JSON) where the API's JSON was
  /// expected — whatever its status, even 200. Counted as a gateway failure.
  var isHostPage: Bool {
    if case .httpStatus(let code, let data) = self {
      return code != 401 && APIHostPool.isHostPageBody(data)
    }
    return false
  }
}

/// A soft retry for a list page that failed on a gateway error. The host pool has
/// already walked every mirror, so this only waits and asks once more — twice at most,
/// with growing pauses and jitter, so a whole audience coming back after an outage does
/// not land on kino.pub in the same second.
public enum GatewayPageRetry {
  /// Pauses before the 1st and 2nd retry. After those the surface shows its Try Again.
  static let baseDelays: [Double] = [4, 12]

  /// How long to wait before retry number `attempt` (0-based), or nil to give up.
  public static func delay(beforeRetry attempt: Int, after error: Error,
                           jitter: Double = Double.random(in: 0...0.5)) -> Swift.Duration? {
    guard (error as? APIClientError)?.isGatewayFailure == true,
          baseDelays.indices.contains(attempt) else { return nil }
    let base = baseDelays[attempt]
    return Swift.Duration.milliseconds(Int(base * (1 + jitter) * 1000))
  }
}
