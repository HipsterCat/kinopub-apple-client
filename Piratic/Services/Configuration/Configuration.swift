import Foundation

protocol Configuration: Sendable {
  var clientID: String { get }
  var clientSecret: String { get }
  var baseURL: String { get }
  /// Cloudflare Worker base for TMDB JSON. Empty when unset — TMDB stays off.
  var tmdbProxyBaseURL: String? { get }
}

protocol ConfigurationProvider {
  var configuration: Configuration { get set }
}
