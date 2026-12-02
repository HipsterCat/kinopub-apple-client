import Foundation
import PiraticLogging

/// Minimal HTTP client that surfaces status codes (unlike KinoPubBackend.APIClient).
public actor MetadataHTTPClient {
  private let session: URLSession
  private let decoder: JSONDecoder

  public init(session: URLSession = .shared) {
    self.session = session
    // Explicit CodingKeys on DTOs — do not use convertFromSnakeCase.
    self.decoder = JSONDecoder()
  }

  /// `cachePolicy`: a source that keeps its own cache (MustSource) passes
  /// `.reloadIgnoringLocalCacheData`, so URLSession's copy cannot hand back a stale answer.
  public func getData(url: URL, headers: [String: String] = [:],
                      cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy) async throws -> Data {
    var request = URLRequest(url: url, cachePolicy: cachePolicy)
    request.httpMethod = "GET"
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    for (key, value) in headers {
      request.setValue(value, forHTTPHeaderField: key)
    }

    let activity = NetworkActivity.begin(request)
    defer { NetworkActivity.end(activity) }
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw MetadataError.httpStatus(-1)
    }
    guard (200..<300).contains(http.statusCode) else {
      throw MetadataError.httpStatus(http.statusCode)
    }
    return data
  }

  public func get<T: Decodable>(_ type: T.Type, url: URL, headers: [String: String] = [:]) async throws -> T {
    let data = try await getData(url: url, headers: headers)
    return try decode(T.self, from: data)
  }

  /// Decode from raw data — used by tests with fixtures and by the disk cache.
  public nonisolated func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    do {
      return try JSONDecoder().decode(T.self, from: data)
    } catch {
      throw MetadataError.decodingFailed
    }
  }
}

public enum MetadataTiming {
  public static func milliseconds(since start: ContinuousClock.Instant) -> Int {
    let parts = start.duration(to: ContinuousClock().now).components
    let ms = parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
    return Int(ms)
  }
}
