import Foundation

public struct Subtitle: Codable, Hashable, Sendable {
  public let lang: String
  public let shift: Int
  public let embed: Bool
  public let url: String

  public init(lang: String, shift: Int, embed: Bool, url: String) {
    self.lang = lang
    self.shift = shift
    self.embed = embed
    self.url = url
  }
}
