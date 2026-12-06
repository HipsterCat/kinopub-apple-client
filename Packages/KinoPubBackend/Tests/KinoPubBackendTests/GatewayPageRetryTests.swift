import Foundation
import Testing
@testable import KinoPubBackend

struct GatewayPageRetryTests {
  @Test func gatewayStatusesRetryTwiceWithGrowingPauses() {
    for code in [502, 503, 504] {
      let error = APIClientError.httpStatus(code, data: nil)
      #expect(error.isGatewayFailure)
      #expect(GatewayPageRetry.delay(beforeRetry: 0, after: error, jitter: 0) == Swift.Duration.seconds(4))
      #expect(GatewayPageRetry.delay(beforeRetry: 1, after: error, jitter: 0) == Swift.Duration.seconds(12))
      #expect(GatewayPageRetry.delay(beforeRetry: 2, after: error, jitter: 0) == nil)
    }
  }

  @Test func otherFailuresAreNotRetried() {
    let errors: [Error] = [
      APIClientError.httpStatus(500, data: nil),
      APIClientError.httpStatus(401, data: nil),
      APIClientError.urlError,
      URLError(.timedOut)
    ]
    for error in errors {
      #expect(GatewayPageRetry.delay(beforeRetry: 0, after: error) == nil)
    }
  }
}
