//
//  PlayerTabsUITests.swift
//  PiraticUITests
//
//  The tvOS player's Info strip on a fixture series, no session needed:
//  `-PIRATICDetailFixture seasonStrip` with `-PIRATICFixtureRealPlayer`, so Play on the
//  hero opens the real `AVPlayerViewController` on Apple's sample stream with the series'
//  episodes behind it. Shots of every tab land in /tmp/piratic-detail-shots.
//

#if os(tvOS)
import XCTest

final class PlayerTabsUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  /// Play → Info opens → Right onto the season playing, Right onto Up Next, each shot as it
  /// is selected and again after Down. Then back to the season after moving one tile on: Down
  /// returns to that tile, not the opening one. AVKit's tab cells carry no labels in the
  /// accessibility tree (tvOS 27.2), so the walk is by key and the shots say which tab is
  /// which; the shots are what to look at. Every tab's content is the same height, so the
  /// strip never moves.
  func testTabsOfASeriesEpisode() throws {
    try openPlayer()
    let strip = app.collectionViews["AVInfoMenuCollection"]
    try shoot("player-tabs-0-info")
    let stripY = strip.frame.minY
    for (index, name) in ["season", "upnext"].enumerated() {
      press(.right)
      try shoot("player-tabs-\(index + 1)-\(name)")
      XCTAssertTrue(strip.exists, "\(name): the strip is gone")
      XCTAssertEqual(strip.frame.minY, stripY, accuracy: 1,
                     "\(name) moved the strip from \(stripY) to \(strip.frame.minY)")
      press(.down)
      try shoot("player-tabs-\(index + 1)-\(name)-focused")
      if name == "season" {
        // One tile on, so coming back has somewhere else to return to.
        press(.right)
      }
      press(.up)
    }
    // Back to the season: Down lands where the remote left it.
    press(.left)
    press(.down)
    try shoot("player-tabs-4-season-again")
    press(.up)
    // Up from the strip: the transport bar, its title view and its buttons — Picture in
    // Picture among them.
    press(.up)
    try shoot("player-tabs-3-transport")
  }

  /// Episode 2 of ten playing: the Episodes tab opens on it with a piece of episode 1
  /// showing before it, and Down lands on it. Shot in both styles of the tab
  /// (`FeatureFlag.playerTabsPlatter`).
  func testEpisodesOpenInTheMiddleOfASeason() throws {
    for (style, platter) in [("open", "<false/>"), ("platter", "<true/>")] {
      try openPlayer(extra: ["-PIRATICFixtureOpensAt", "2", "-featureFlag.playerTabsPlatter", platter])
      press(.right)
      try shoot("player-midseason-\(style)")
      press(.down)
      try shoot("player-midseason-\(style)-focused")
      app.terminate()
    }
  }

  /// What a thin card does on a real connection: the title's facts reach the player seconds
  /// after the stream starts (`-PIRATICSlowInfo`). The Info tab must be there anyway, first,
  /// with no key press to wake it (Sasha, 2026-10-23: from Home's banner the strip showed
  /// only Episodes and Up Next until Down was pressed).
  func testInfoTabArrivesWithLateMetadata() throws {
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing",
                            "-PIRATICDetailFixture", "seasonStrip",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-PIRATICSlowInfo", "6",
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU"]
    app.launch()
    let play = app.buttons.matching(identifier: "piratic.hero.play").firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the fixture page never painted")
    Thread.sleep(forTimeInterval: 2)
    XCUIRemote.shared.press(.select)
    Thread.sleep(forTimeInterval: 3)
    // One press shows the controls before the facts arrive; then nothing until after.
    XCUIRemote.shared.press(.down)
    Thread.sleep(forTimeInterval: 1.5)
    try shoot("player-lateinfo-0-before")
    Thread.sleep(forTimeInterval: 8)
    // The controls have hidden by now; the first press after the facts landed brings the
    // strip back, and Info must lead it — the shot is the check (AVKit's tab cells carry
    // no labels on tvOS 27.2).
    XCUIRemote.shared.press(.down)
    Thread.sleep(forTimeInterval: 2)
    try shoot("player-lateinfo-1-after")
    let goToShow = app.buttons["Перейти к деталям"]
    for _ in 0..<3 where !goToShow.exists {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 2)
    }
    try shoot("player-lateinfo-2-info")
    XCTAssertTrue(goToShow.exists, "Info never opened\n\(app.debugDescription)")
  }

  /// Down pressed at once, while the stream is still opening (a playlist held back by
  /// `tools/slow-hls-server.py 6`, which must be running): the
  /// strip that comes up must lead with Info, as it does once the stream plays (Sasha,
  /// 2026-10-25: from most places a quick Down showed Episodes and Up Next with no Info).
  func testInfoLeadsTheStripOnAnEarlyDown() throws {
    try XCTSkipUnless(slowHLSIsListening(),
                      "start tools/slow-hls-server.py 6; CI starts it for the tvOS test job")
    app = XCUIApplication()
    app.launchArguments += ["-ui-testing",
                            "-PIRATICDetailFixture", "seasonStrip",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-PIRATICFixtureStream", "http://127.0.0.1:8765/slow.m3u8",
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU"]
    app.launch()
    let play = app.buttons.matching(identifier: "piratic.hero.play").firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the fixture page never painted")
    Thread.sleep(forTimeInterval: 2)
    XCUIRemote.shared.press(.select)
    Thread.sleep(forTimeInterval: 1)
    // Down every second while the stream opens; no strip may come up without Info, and
    // Info leads it. Which way the first strip comes up depends on when the stream opens:
    // a Down while it is still opening opens Info on its own; a Down just after it opened
    // brings the transport bar with the tabs' titles closed — Info, Season 2, Up Next
    // (CI 2026-11-29, player-early-3). Either is right; then Info must open and hold its
    // Go to Show.
    let strip = app.collectionViews["AVInfoMenuCollection"]
    let tabs = strip.cells
    // Label match — AVKit sometimes exposes the action as a non-Button element while
    // the slow playlist is still opening (CI 2026-11-24).
    let goToShow = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Перейти к деталям")).firstMatch
    for step in 0..<20 {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 1)
      try shoot("player-early-\(step)")
      guard strip.exists, tabs.count > 0 else { continue }
      // A tab cell has no label of its own; its title is the text inside.
      let titles = tabs.allElementsBoundByIndex
        .sorted { $0.frame.minX < $1.frame.minX }
        .map { $0.staticTexts.firstMatch.label }
      XCTAssertEqual(titles.first, "Сведения", "a strip without Info leading came up at step \(step): \(titles)")
      if !goToShow.exists {
        // The titles are closed: Down takes focus to them, onto Info, which opens it.
        XCUIRemote.shared.press(.down)
      }
      XCTAssertTrue(goToShow.waitForExistence(timeout: 8),
                    "Info never opened its Go to Show (step \(step), tabs \(titles))\n\(app.debugDescription)")
      try shoot("player-early-info")
      return
    }
    XCTFail("the stream never opened")
  }

  /// *Go to Show* from the Info tab: the panel goes away first, then the title page comes —
  /// the Apple TV app's order. The panel must never sit over the page (Sasha, 2026-10-25).
  /// The shots after Select are the record; the test asserts the page arrived.
  func testGoToShowClosesThePanelFirst() throws {
    try openPlayer()
    let goToShow = app.buttons["Перейти к деталям"]
    for _ in 0..<4 where !goToShow.hasFocus {
      press(.down)
    }
    XCTAssertTrue(goToShow.hasFocus, "Go to Show never took focus\n\(app.debugDescription)")
    XCUIRemote.shared.press(.select)
    for frame in 0..<6 {
      try shoot("player-goto-\(frame)")
    }
    Thread.sleep(forTimeInterval: 2)
    try shoot("player-goto-page")
    XCTAssertFalse(app.collectionViews["AVInfoMenuCollection"].exists, "the player's strip is still up")
    XCTAssertTrue(app.buttons.matching(identifier: "piratic.hero.play").firstMatch.waitForExistence(timeout: 5),
                  "the title page never came")
  }

  private func press(_ button: XCUIRemote.Button) {
    XCUIRemote.shared.press(button)
    Thread.sleep(forTimeInterval: 2)
  }

  /// `tools/slow-hls-server.py` answers `/ok` itself; it 302s other paths, `/slow.m3u8` after a sleep.
  /// A refused connection means the script is not running; do not hit `/slow.m3u8`.
  private func slowHLSIsListening() -> Bool {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:8765/ok")!)
    request.timeoutInterval = 1.5
    var ok = false
    let sem = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { _, response, _ in
      ok = response != nil
      sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + 2)
    return ok
  }

  // MARK: - Helpers

  private func openPlayer(extra: [String] = []) throws {
    app = XCUIApplication()
    app.launchArguments += extra
    app.launchArguments += ["-ui-testing",
                            "-PIRATICDetailFixture", "seasonStrip",
                            "-PIRATICFixtureRealPlayer", "YES",
                            "-PIRATICForceColorScheme", "dark",
                            "-AppleLanguages", "(ru)",
                            "-AppleLocale", "ru_RU"]
    app.launch()
    let play = app.buttons.matching(identifier: "piratic.hero.play").firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 30), "the fixture page never painted")
    Thread.sleep(forTimeInterval: 2)
    XCUIRemote.shared.press(.select)
    // The sample stream takes a while to start, slower on tvOS 26.5; until it does AVKit
    // has no Info tab and the walk below would be off by one.
    Thread.sleep(forTimeInterval: 10)

    // AVKit's strip exists only once the stream is up and the controls show.
    let strip = app.collectionViews["AVInfoMenuCollection"]
    let deadline = Date().addingTimeInterval(60)
    while Date() < deadline, !strip.exists {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 2)
    }
    XCTAssertTrue(strip.exists, "the player never showed its tabs\n\(app.debugDescription)")
    // The first Down may show only the transport bar, the strip folded under it (tvOS 26.5);
    // Info is open once its own button is there — focus is then on the «Info» pill.
    let goToShow = app.buttons["Перейти к деталям"]
    for _ in 0..<4 where !goToShow.exists {
      XCUIRemote.shared.press(.down)
      Thread.sleep(forTimeInterval: 2)
    }
    XCTAssertTrue(goToShow.exists, "Info never opened\n\(app.debugDescription)")
    Thread.sleep(forTimeInterval: 1)
  }

  private func shoot(_ name: String) throws {
    let screenshot = app.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    let dir = URL(fileURLWithPath: "/tmp/piratic-detail-shots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try screenshot.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
  }
}
#endif
