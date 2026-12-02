import Foundation

public struct Author: Codable, Hashable, Sendable {
  public let id: Int
  public let title: String?
  public let shortTitle: String?
}
