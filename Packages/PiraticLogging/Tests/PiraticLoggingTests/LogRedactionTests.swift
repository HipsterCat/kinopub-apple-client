import XCTest
@testable import PiraticLogging

final class LogRedactionTests: XCTestCase {

  func testDeviceTokenPollHidesSecretAndCode() {
    let url = URL(string: "https://api.example.com/oauth2/device?client_id=xbmc&client_secret=s3cr3t&code=abc123&grant_type=device_token")!
    let logged = LogRedaction.redacted(url)
    XCTAssertFalse(logged.contains("s3cr3t"))
    XCTAssertFalse(logged.contains("abc123"))
    XCTAssertTrue(logged.contains("client_id=xbmc"))
    XCTAssertTrue(logged.contains("grant_type=device_token"))
    XCTAssertTrue(logged.contains("client_secret=***"))
  }

  func testRefreshTokenHidden() {
    let url = URL(string: "https://api.example.com/oauth2/token?grant_type=refresh_token&refresh_token=r1")!
    XCTAssertFalse(LogRedaction.redacted(url).contains("=r1"))
  }

  func testPlainURLUnchanged() {
    let url = URL(string: "https://api.example.com/v1/items?type=movie&page=2")!
    XCTAssertEqual(LogRedaction.redacted(url), url.absoluteString)
    XCTAssertEqual(LogRedaction.redacted(nil), "?")
  }
}
