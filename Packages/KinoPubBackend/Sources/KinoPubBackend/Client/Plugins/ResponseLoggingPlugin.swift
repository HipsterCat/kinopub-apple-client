import Foundation
import OSLog
import PiraticLogging

public final class ResponseLoggingPlugin: APIClientPlugin {

  public init() {}

  public func prepare(_ request: URLRequest) -> URLRequest {
    return request
  }

  public func willSend(_ request: URLRequest) {}

  /// One line per response: status, URL, size. Bodies are not dumped — a single
  /// history page would flood the console with megabytes of JSON. Secrets in the query
  /// (the OAuth client secret, device code, tokens) are masked.
  public func didReceive(_ response: URLResponse, data: Data?) {
    guard let http = response as? HTTPURLResponse else { return }
    let size = data?.count ?? 0
    Logger.backend.debug("Response \(http.statusCode) \(LogRedaction.redacted(http.url)) \(size)b")
  }
}
