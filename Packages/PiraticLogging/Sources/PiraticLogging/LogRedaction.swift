//
//  LogRedaction.swift
//  PiraticLogging
//
//  Request URLs go into the console and into logs people paste into chats. The OAuth
//  device flow carries the client secret and the device code in its query, and token
//  refreshes carry the refresh token: their values are replaced before a URL is logged.
//

import Foundation

public enum LogRedaction {

  /// Query items whose value never reaches a log. Lower-case; matched case-insensitively.
  public static let sensitiveQueryItems: Set<String> = [
    "client_secret", "code", "device_code", "access_token", "refresh_token",
    "api_key", "apikey", "token", "password",
    "uid", "account_email"  // a private Lampac server's viewer id
  ]

  /// `url` with every sensitive query value replaced by `***`; the rest unchanged.
  public static func redacted(_ url: URL?) -> String {
    guard let url else { return "?" }
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let items = components.queryItems, !items.isEmpty else {
      return url.absoluteString
    }
    var changed = false
    components.queryItems = items.map { item in
      guard item.value != nil, sensitiveQueryItems.contains(item.name.lowercased()) else { return item }
      changed = true
      return URLQueryItem(name: item.name, value: "***")
    }
    guard changed else { return url.absoluteString }
    return components.string ?? url.absoluteString
  }
}
