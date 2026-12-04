import Foundation

public struct Duration: Codable, Hashable, Sendable {
  public let average: Double
  public let total: TimeInterval

  public init(average: Double, total: TimeInterval) {
    self.average = average
    self.total = total
  }
}

public extension Duration {
  var totalFormatted: String {
    let formatter = DateComponentsFormatter()
    #if os(iOS) || os(visionOS)
    formatter.allowedUnits = [.hour, .minute, .second, .nanosecond]
    #endif
    formatter.unitsStyle = .positional
    return formatter.string(from: self.total) ?? ""
  }
}
