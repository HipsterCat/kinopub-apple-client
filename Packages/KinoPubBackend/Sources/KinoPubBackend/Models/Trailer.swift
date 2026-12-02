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
