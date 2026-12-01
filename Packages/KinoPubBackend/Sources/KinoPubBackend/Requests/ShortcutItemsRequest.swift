//
//  ShortcutItemsRequest.swift
//
//
//  Created by Kirill Kunst on 28.07.2023.
//

import Foundation

public struct ShortcutItemsRequest: Endpoint {

  private var shortcut: MediaShortcut
  private var typeParameters: [String: Any]
  private var page: Int?
  private var perPage: Int?

  public init(shortcut: MediaShortcut, contentType: MediaType, page: Int? = nil, perPage: Int? = nil) {
    self.shortcut = shortcut
    self.typeParameters = ["type": contentType.rawValue]
    self.page = page
    self.perPage = perPage
  }

  /// A shortcut narrowed by a filter's server parameters: several types, a genre, a
  /// quality. `/v1/items/hot`, `/popular` and `/fresh` honour `type=a,b` and `genre=`
  /// (2026-12-01, probed: hot anime 29 of 96 series). The filter's sort is not sent:
  /// a shortcut has its own order.
  public init(shortcut: MediaShortcut, filter: LibraryFilter, page: Int? = nil, perPage: Int? = nil) {
    self.shortcut = shortcut
    self.typeParameters = filter.serverParameters
    self.page = page
    self.perPage = perPage
  }

  public var path: String {
    "/v1/items/\(shortcut.rawValue)"
  }

  public var method: String {
    "GET"
  }

  public var parameters: [String: Any]? {
    var params = typeParameters

    if let page = page {
      params["page"] = "\(page)"
    }

    if let perPage = perPage {
      params["perpage"] = "\(perPage)"
    }

    return params
  }

  public var headers: [String: String]? {
    nil
  }

  public var forceSendAsGetParams: Bool { false }
}
