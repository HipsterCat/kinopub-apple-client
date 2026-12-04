import Foundation

public struct TypeClass: Codable, Hashable, Sendable {
  public let id: Int
  public let title: String?
  public let shortTitle: String?

  private enum CodingKeys: String, CodingKey {
    case id = "id"
    case title = "title"
    case shortTitle = "short_title"
  }

  public init(id: Int, title: String?, shortTitle: String? = nil) {
    self.id = id
    self.title = title
    self.shortTitle = shortTitle
  }

}
