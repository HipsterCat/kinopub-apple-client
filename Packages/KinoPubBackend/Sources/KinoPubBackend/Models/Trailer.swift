//
//  Trailer.swift
//
//
//  Created by Kirill Kunst on 21.07.2023.
//

import Foundation

public struct Trailer: Codable, Hashable, Sendable {
  public let id: Int
  public let file: String
  public let url: String?

  public init(id: Int, file: String, url: String?) {
    self.id = id
    self.file = file
    self.url = url
  }
}
