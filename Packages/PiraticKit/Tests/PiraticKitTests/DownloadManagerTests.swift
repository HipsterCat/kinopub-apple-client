import Foundation
import XCTest
@testable import PiraticKit

@MainActor
final class DownloadManagerTests: XCTestCase {

  // MARK: - Test Variables

  var downloadManager: DownloadManager<TestMeta>!
  var database: DownloadedFilesDatabase<TestMeta>!
  var fileSaverMock: FileSaverMock!

  private let url = URL(string: "http://example.com/testfile.txt")!
  private let metadata = TestMeta(id: 1, title: "Test")

  // MARK: - Test Setup

  override func setUp() async throws {
    fileSaverMock = FileSaverMock()
    database = DownloadedFilesDatabase<TestMeta>(fileSaver: fileSaverMock)
    downloadManager = DownloadManager<TestMeta>(fileSaver: fileSaverMock, database: database)
  }

  override func tearDown() async throws {
    downloadManager = nil
    database = nil
    fileSaverMock = nil
  }

  // MARK: - Helpers

  /// Registers a download without going through `startDownload`, which would spin up
  /// the shared background `URLSession`. Only one test does that on purpose.
  @discardableResult
  private func registerDownload() -> Download<TestMeta> {
    let download = Download(url: url, metadata: metadata, manager: downloadManager)
    downloadManager.activeDownloads[url] = download
    return download
  }

  // MARK: - Test Methods

  func testStartDownloadRegistersAnActiveDownload() {
    let download = downloadManager.startDownload(url: url, withMetadata: metadata)

    XCTAssertEqual(download.url, url)
    XCTAssertEqual(download.metadata, metadata)
    XCTAssertEqual(download.state, .inProgress)
    XCTAssertNotNil(downloadManager.activeDownloads[url])

    download.pause()
    downloadManager.completeDownload(url)
  }

  func testCompleteDownloadRemovesTheActiveDownload() {
    registerDownload()

    downloadManager.completeDownload(url)

    XCTAssertNil(downloadManager.activeDownloads[url])
  }

  func testRemoveDownloadRemovesTheActiveDownload() {
    registerDownload()

    downloadManager.removeDownload(for: url)

    XCTAssertNil(downloadManager.activeDownloads[url])
  }

  func testRemoveDownloadIsANoOpForAnUnknownURL() {
    registerDownload()

    downloadManager.removeDownload(for: URL(string: "http://example.com/other.txt")!)

    XCTAssertNotNil(downloadManager.activeDownloads[url])
  }

  func testFinishingADownloadSavesTheFileAndRecordsIt() async {
    registerDownload()
    let location = URL(fileURLWithPath: "/path/to/temporary/location.txt")
    let task = URLSessionDownloadTask.mock(url: url)

    downloadManager.urlSession(.shared, downloadTask: task, didFinishDownloadingTo: location)

    XCTAssertTrue(fileSaverMock.didSaveFileCalled)
    XCTAssertEqual(fileSaverMock.savedFileSourceURL, location)
    XCTAssertEqual(fileSaverMock.savedFileDestinationURL,
                   fileSaverMock.getDocumentsDirectoryURL(forFilename: "testfile.txt"))
    XCTAssertEqual(database.readData()?.map(\.localFilename), ["testfile.txt"])
    await drainMainQueue()
    XCTAssertNil(downloadManager.activeDownloads[url], "the download should no longer be active")
  }

  /// An error page or an empty body in place of the file (a resume answered «200, 0
  /// bytes»): nothing is saved, and the download stays, paused, to be started again.
  func testAnEmptyAnswerKeepsTheDownloadPaused() async {
    registerDownload()
    let location = FileManager.default.temporaryDirectory
      .appendingPathComponent("empty-\(UUID().uuidString).mp4")
    FileManager.default.createFile(atPath: location.path, contents: Data())
    let task = URLSessionDownloadTask.mock(url: url)

    downloadManager.urlSession(.shared, downloadTask: task, didFinishDownloadingTo: location)

    await drainMainQueue()
    XCTAssertFalse(fileSaverMock.didSaveFileCalled)
    XCTAssertNil(database.readData())
    XCTAssertEqual(downloadManager.activeDownloads[url]?.state, .paused)
  }

  /// A CDN 504 is retried on its own, without a failure; once the retries are spent the
  /// download stops, paused, and the failure is reported (2026-12-09).
  func testAGatewayErrorRetriesBeforeFailing() {
    let download = registerDownload()
    download.state = .inProgress
    downloadManager.retryDelayScale = 1_000_000  // the scheduled restarts never fire here
    var failures = 0
    downloadManager.onDownloadFailed = { _, _, _ in failures += 1 }

    for _ in 0..<3 {
      downloadManager.keepAfterBadAnswer(url, status: 504)
      XCTAssertEqual(download.state, .inProgress)
      XCTAssertEqual(failures, 0)
    }
    downloadManager.keepAfterBadAnswer(url, status: 504)

    XCTAssertEqual(download.state, .paused)
    XCTAssertEqual(failures, 1)
  }

  /// An expired link (403) never works again: the row is dropped, with the failure reported.
  func testARefusedLinkDropsTheDownload() {
    let download = registerDownload()
    download.state = .inProgress
    var failures = 0
    downloadManager.onDownloadFailed = { _, _, _ in failures += 1 }

    downloadManager.keepAfterBadAnswer(url, status: 403)

    XCTAssertNil(downloadManager.activeDownloads[url])
    XCTAssertEqual(failures, 1)
  }

  /// An expired link with a fresh one to be had: the download starts over from it, no failure.
  func testARefusedLinkStartsOverFromAFreshOne() async {
    let download = registerDownload()
    download.state = .inProgress
    let fresh = URL(string: "http://example.com/fresh/testfile.txt")!
    var failures = 0
    downloadManager.onDownloadFailed = { _, _, _ in failures += 1 }
    downloadManager.refreshLink = { _, _ in fresh }

    downloadManager.keepAfterBadAnswer(url, status: 403)
    for _ in 0..<20 where downloadManager.activeDownloads[fresh] == nil {
      await Task.yield()
    }

    XCTAssertNil(downloadManager.activeDownloads[url])
    XCTAssertEqual(downloadManager.activeDownloads[fresh]?.metadata, metadata)
    XCTAssertEqual(failures, 0)
    downloadManager.activeDownloads[fresh]?.pause()
    downloadManager.completeDownload(fresh)
  }

  /// No fresh link: the row goes, reported.
  func testARefusedLinkWithNoFreshOneIsDropped() async {
    let download = registerDownload()
    download.state = .inProgress
    var failures = 0
    downloadManager.onDownloadFailed = { _, _, _ in failures += 1 }
    downloadManager.refreshLink = { _, _ in nil }

    downloadManager.keepAfterBadAnswer(url, status: 403)
    for _ in 0..<20 where failures == 0 { await Task.yield() }

    XCTAssertNil(downloadManager.activeDownloads[url])
    XCTAssertEqual(failures, 1)
  }

  func testOnlyGatewayErrorsAreRetried() {
    XCTAssertEqual(DownloadManager<TestMeta>.serverErrorRetryDelay(status: 504, attempt: 0), 5)
    XCTAssertNotNil(DownloadManager<TestMeta>.serverErrorRetryDelay(status: 503, attempt: 2))
    XCTAssertNil(DownloadManager<TestMeta>.serverErrorRetryDelay(status: 504, attempt: 3))
    XCTAssertNil(DownloadManager<TestMeta>.serverErrorRetryDelay(status: 403, attempt: 0))
    XCTAssertNil(DownloadManager<TestMeta>.serverErrorRetryDelay(status: 404, attempt: 0))
  }

  func testFinishingADownloadRecordsNothingWhenSavingFails() async {
    registerDownload()
    fileSaverMock.shouldThrowError = true
    let task = URLSessionDownloadTask.mock(url: url)

    downloadManager.urlSession(.shared,
                               downloadTask: task,
                               didFinishDownloadingTo: URL(fileURLWithPath: "/tmp/location.txt"))

    await drainMainQueue()
    XCTAssertNil(database.readData())
    XCTAssertNil(downloadManager.activeDownloads[url])
  }

  /// The session calls on its own queue, with the main thread busy: the file is moved and
  /// recorded before the callback returns, the rest follows on the main actor in order.
  func testCallbacksFromTheSessionsQueueReachTheMainActorInOrder() async {
    let download = registerDownload()
    let task = URLSessionDownloadTask.mock(url: url)
    let manager = downloadManager!
    let saver = fileSaverMock!
    let location = URL(fileURLWithPath: "/tmp/movie.mp4")
    var events: [String] = []
    let observation = download.$progress.dropFirst().sink { events.append("progress \($0)") }
    manager.onDownloadFinished = { [url] finished, meta in
      XCTAssertEqual(finished, url)
      XCTAssertEqual(meta, TestMeta(id: 1, title: "Test"))
      events.append("finished")
    }
    manager.backgroundCompletionHandler = { events.append("events delivered") }

    let savedBeforeReturning = DispatchQueue(label: "session").sync {
      manager.urlSession(.shared, downloadTask: task, didWriteData: 1,
                         totalBytesWritten: 1, totalBytesExpectedToWrite: 2)
      manager.urlSession(.shared, downloadTask: task, didFinishDownloadingTo: location)
      manager.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
      return saver.savedFileSourceURL
    }

    XCTAssertEqual(savedBeforeReturning, location)
    XCTAssertEqual(events, [])
    await drainMainQueue()
    XCTAssertEqual(events, ["progress 0.5", "finished", "events delivered"])
    XCTAssertNil(manager.activeDownloads[url])
    observation.cancel()
  }

  /// A download removed before its file arrives is not saved.
  func testAFileOfARemovedDownloadIsNotSaved() async {
    registerDownload()
    downloadManager.removeDownload(for: url)

    downloadManager.urlSession(.shared, downloadTask: .mock(url: url),
                               didFinishDownloadingTo: URL(fileURLWithPath: "/tmp/movie.mp4"))

    XCTAssertFalse(fileSaverMock.didSaveFileCalled)
    XCTAssertNil(database.readData())
  }

  func testProgressIsPublishedWhileDownloading() async {
    let download = registerDownload()
    let task = URLSessionDownloadTask.mock(url: url)
    let progressUpdated = expectation(description: "progress updated")

    let observation = download.$progress
      .dropFirst()
      .sink { progress in
        XCTAssertEqual(progress, 0.5, accuracy: 0.001)
        progressUpdated.fulfill()
      }

    downloadManager.urlSession(.shared,
                               downloadTask: task,
                               didWriteData: 1024,
                               totalBytesWritten: 1024,
                               totalBytesExpectedToWrite: 2048)

    await fulfillment(of: [progressUpdated], timeout: 1.0)
    observation.cancel()
  }

  // MARK: - Pause, failure, removal

  /// Pausing cancels the task "by producing resume data"; the session then reports a
  /// cancellation. That used to drop the download from the list.
  func testCancellationOfAPausedDownloadKeepsIt() async {
    let download = registerDownload()
    download.state = .paused
    let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)

    downloadManager.urlSession(.shared, task: URLSessionDownloadTask.mock(url: url), didCompleteWithError: cancelled)
    await drainMainQueue()

    XCTAssertNotNil(downloadManager.activeDownloads[url])
    XCTAssertEqual(download.state, .paused)
  }

  /// The session gave up but left resume data (network, force quit): keep it, paused.
  func testFailureWithResumeDataPausesTheDownload() async {
    let download = registerDownload()
    download.state = .inProgress
    let lost = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost,
                       userInfo: [NSURLSessionDownloadTaskResumeData: Data([1, 2, 3])])

    downloadManager.urlSession(.shared, task: URLSessionDownloadTask.mock(url: url), didCompleteWithError: lost)
    await drainMainQueue()

    XCTAssertNotNil(downloadManager.activeDownloads[url])
    XCTAssertEqual(download.state, .paused)
    XCTAssertEqual(download.resumeData, Data([1, 2, 3]))
  }

  func testFailureWithoutResumeDataDropsTheDownload() async {
    let download = registerDownload()
    download.state = .inProgress
    let failed = NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse)

    downloadManager.urlSession(.shared, task: URLSessionDownloadTask.mock(url: url), didCompleteWithError: failed)
    await drainMainQueue()

    XCTAssertNil(downloadManager.activeDownloads[url])
  }

  /// ETA is size-based and EMA-smoothed — a single slow sample must not leap to an hour.
  func testTransferETAIsSmoothedAgainstSpikes() async {
    let download = registerDownload()
    download.updateTransfer(bytesWritten: 1_000_000, totalBytes: 100_000_000)
    try? await Task.sleep(nanoseconds: 600_000_000)
    download.updateTransfer(bytesWritten: 2_000_000, totalBytes: 100_000_000)
    let first = download.remainingTime
    XCTAssertNotNil(first)
    try? await Task.sleep(nanoseconds: 600_000_000)
    // Tiny advance → instant speed collapses; smoothed ETA should stay finite and not explode.
    download.updateTransfer(bytesWritten: 2_000_100, totalBytes: 100_000_000)
    let second = download.remainingTime
    XCTAssertNotNil(second)
    if let first, let second {
      XCTAssertLessThan(second, first * 3, "ETA should not jump more than ~3× on a slow chunk")
    }
  }
}

// MARK: - Mock Helpers

extension URLSessionDownloadTask {
  private static let mockSession = URLSession(configuration: .ephemeral)

  static func mock(url: URL) -> URLSessionDownloadTask {
    mockSession.downloadTask(with: url)
  }
}
