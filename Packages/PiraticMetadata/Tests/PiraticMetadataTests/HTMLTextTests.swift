import XCTest
@testable import PiraticMetadata

final class HTMLTextTests: XCTestCase {
  func testNumericEntitiesInAKinopoiskFact() {
    // The fact on «Властелины вселенной» as kpapp.link sends it (Sasha, 2026-12-09).
    let raw = "Дольф Лундгрен, исполнивший роль Хи-Мена в фильме Гэри Годдарда "
      + "<a href=\"/film/9493/\" class=\"all\">&#171;Повелители вселенной&#187;</a> (1987)"
    XCTAssertEqual(HTMLText.plain(raw),
                   "Дольф Лундгрен, исполнивший роль Хи-Мена в фильме Гэри Годдарда «Повелители вселенной» (1987)")
  }

  func testNamedDecimalHexAndDoubleEscaped() {
    XCTAssertEqual(HTMLText.plain("&laquo;a&raquo; &#8212; &#x2014; &mdash; &hellip;"), "«a» — — — …")
    XCTAssertEqual(HTMLText.plain("&amp;#171;x&amp;#187;"), "«x»")
    XCTAssertEqual(HTMLText.plain("R&D &unknown; 5 & 6"), "R&D &unknown; 5 & 6")
    XCTAssertEqual(HTMLText.plain("a&#160;b&nbsp;c"), "a b c")
    XCTAssertEqual(HTMLText.plain("&#0;"), "&#0;")
  }

  func testLineBreaksKept() {
    XCTAssertEqual(HTMLText.plain("one <br />\r\n<br />\r\n<br/>two</p><p>three"), "one\n\ntwo\nthree")
  }

  func testStripHTMLIsTheSharedDecoder() {
    XCTAssertEqual(KinopoiskSource.stripHTML("&#171;Тор&#187;"), "«Тор»")
  }
}
