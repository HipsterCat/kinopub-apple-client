import Foundation

/// Where pictures are fetched from (Sasha 2026-12-03). The worker answers on api.piratic.app,
/// but from Dubai (du) Cloudflare serves that zone out of London, ~160 ms a round trip, while
/// CloudFront answers from Dubai. `ImageBaseURL` in Info.plist (`https://img.piratic.app`, a
/// CloudFront distribution whose origin is the same worker) replaces the worker host in picture
/// URLs only: `/img/…` routes and the `/t/p/…` TMDB forwarder. API calls, admin writes and
/// everything else stay on the worker host. No key → pictures come from the worker as before.
public enum ImageHost {
  public static let base: URL? = {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "ImageBaseURL") as? String,
          !raw.isEmpty, let url = URL(string: raw), url.host != nil else { return nil }
    return url
  }()

  /// `proxyBase` (the worker) for a picture URL, or the image host when one is configured.
  public static func pictures(from proxyBase: URL?) -> URL? {
    guard proxyBase != nil else { return nil }
    return base ?? proxyBase
  }
}
