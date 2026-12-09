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

  @Test func aHostPageInPlaceOfJSONIsAGatewayFailure() {
    let page = Data("<html><head><title>404 Not Found</title></head></html>".utf8)
    for code in [200, 404] {
      let error = APIClientError.httpStatus(code, data: page)
      #expect(error.isGatewayFailure)
      #expect(GatewayPageRetry.delay(beforeRetry: 0, after: error, jitter: 0) == Swift.Duration.seconds(4))
    }
    // Plain text from a CDN counts too; an empty body and kino.pub's own JSON don't.
    #expect(APIClientError.httpStatus(403, data: Data("error code: 1020".utf8)).isGatewayFailure)
    #expect(!APIClientError.httpStatus(404, data: Data()).isGatewayFailure)
    #expect(!APIClientError.httpStatus(404, data: Data(#" {"status":404}"#.utf8)).isGatewayFailure)
    #expect(!APIHostPool.isHostPageBody(Data("null".utf8)))
    #expect(!APIHostPool.isHostPageBody(Data("true".utf8)))
    // 401 keeps its own meaning (session), whatever the body.
    #expect(!APIClientError.httpStatus(401, data: page).isGatewayFailure)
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
