import Foundation
import Testing
@testable import KinoPubBackend

struct KinopubServiceStatusTests {
  // The worker's answer at 2026-12-06 20:20Z, shortened.
  let json = """
  {"page":"https://kinopub.online","checkedAt":"2026-12-06T20:20:00Z","operational":false,
   "ongoing":[{"component":"Site","since":"2026-12-06T19:37:00Z"},{"component":"API","since":"2026-12-06T20:01:00Z"}],
   "recent":[{"component":"API","start":"2026-12-06T20:01:00Z","end":null},
             {"component":"API","start":"2026-12-06T19:10:00Z","end":"2026-12-06T19:45:00Z"}]}
  """

  @Test func decodesWorkerAnswerAndPicksTheAPIOutage() throws {
    let status = try KinopubServiceStatus.decode(Data(json.utf8))
    #expect(!status.operational)
    #expect(status.apiOutage?.component == "API")
    #expect(status.apiOutage?.since == ISO8601DateFormatter().date(from: "2026-12-06T20:01:00Z"))
    #expect(status.recent.first?.end == nil)
    #expect(status.recent.last?.end != nil)
  }

  @Test func operationalHasNoOutage() throws {
    let status = try KinopubServiceStatus.decode(Data("""
    {"page":"https://kinopub.online","checkedAt":"2026-12-06T21:00:00Z","operational":true,"ongoing":[],"recent":[]}
    """.utf8))
    #expect(status.operational)
    #expect(status.apiOutage == nil)
  }
}
