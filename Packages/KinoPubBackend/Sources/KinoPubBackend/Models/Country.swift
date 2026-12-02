import Foundation

public struct Country: Codable, Hashable, Sendable {
  public let id: Int
  public let title: String

  public init(id: Int, title: String) {
    self.id = id
    self.title = title
  }

  private enum CodingKeys: String, CodingKey {
    case id = "id"
    case title = "title"
  }
}
