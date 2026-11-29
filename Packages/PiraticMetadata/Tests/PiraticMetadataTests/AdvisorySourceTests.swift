//
//  AdvisorySourceTests.swift
//
//  Payloads in the shapes our worker answers (workers/tmdb-proxy/src/awards.js,
//  parentsguide.js, dtdd.js).
//

import XCTest
@testable import PiraticMetadata

final class AdvisorySourceTests: XCTestCase {

  func testCommonSenseFromItsSite() throws {
    let json = """
    {"imdb": "tt0816692", "url": "https://www.commonsensemedia.org/movie-reviews/interstellar",
     "age": 11, "stars": 4, "oneLiner": "Ambitious intergalactic drama.", "parentsNeedToKnow": "Parents need to know…",
     "topics": [
       {"id": "violence", "label": "Violence & Scariness", "rating": 4, "positive": false, "text": "Peril."},
       {"id": "drugs", "label": "Drinking, Drugs & Smoking", "rating": 0, "positive": false, "text": null},
       {"id": "role_model", "label": "Positive Role Models", "rating": 7, "positive": true, "text": null}
     ], "talkingPoints": ["Families can talk about Gravity."]}
    """
    let review = try XCTUnwrap(AdvisorySource.commonSense(try JSONDecoder().decode(CommonSenseDTO.self, from: Data(json.utf8))))
    XCTAssertEqual(review.age, 11)
    XCTAssertEqual(review.stars, 4)
    XCTAssertEqual(review.topics.map(\.rating), [4, 0, 5])
    XCTAssertEqual(review.topics.map(\.isPositive), [false, false, true])
    XCTAssertEqual(review.talkingPoints.count, 1)
  }

  func testCommonSenseMissIsNil() throws {
    let review = AdvisorySource.commonSense(try JSONDecoder().decode(CommonSenseDTO.self, from: Data(#"{"imdb": "tt1", "age": null}"#.utf8)))
    XCTAssertNil(review)
  }

  func testAwardsKeepMarksAndPersons() throws {
    let json = """
    {"kinopoisk_id": 4664634, "items": [
      {"name": "Оскар", "logo": "https://avatars.mds.yandex.net/x/orig", "won": true,
       "category": "Лучшая мужская роль", "year": 2024, "persons": ["Киллиан Мерфи"]},
      {"name": "Ника", "logo": null, "won": false, "category": null, "year": null, "persons": []}
    ]}
    """
    let awards = AdvisorySource.awards(try JSONDecoder().decode(AwardsDTO.self, from: Data(json.utf8)))
    XCTAssertEqual(awards.count, 2)
    XCTAssertEqual(awards[0].logo?.host, "avatars.mds.yandex.net")
    XCTAssertEqual(awards[0].persons, ["Киллиан Мерфи"])
    XCTAssertTrue(awards[0].won)
    XCTAssertNil(awards[1].logo)
  }

  func testParentsGuideLevelsAndCertificates() throws {
    let json = """
    {"imdb": "tt15398776", "categories": [
      {"id": "sex", "severity": 2, "votes": 5918, "breakdown": [317, 678, 2546, 2377]},
      {"id": "violence", "severity": 1, "votes": 2116, "breakdown": [223, 1489, 316, 88]},
      {"id": "frightening", "severity": null, "votes": 0, "breakdown": [0, 0, 0, 0]},
      {"id": "spoilers", "severity": 1, "votes": 3, "breakdown": [0, 3, 0, 0]}
    ], "certificates": {"RU": "18+", "US": "R"}, "certificate": null}
    """
    let guide = AdvisorySource.parentsGuide(try JSONDecoder().decode(ParentsGuideDTO.self, from: Data(json.utf8)))
    XCTAssertEqual(guide.categories.map(\.kind), [.sex, .violence, .frightening])
    XCTAssertEqual(guide.categories.map(\.severity), [2, 1, nil])
    XCTAssertEqual(guide.certificates["RU"], "18+")
    XCTAssertFalse(guide.isEmpty)
  }

  func testContentWarningsPresentByVotes() throws {
    let json = """
    {"imdb": "tt0050798", "dtdd_id": 10752, "url": "https://www.doesthedogdie.com/media/10752",
     "topics": [
      {"id": 153, "name": "a dog dies", "name_ru": "Гибель собаки", "yes": 57, "no": 3, "present": true, "comments": 7,
       "severity": {"level": 2, "of": 3, "label": "Depicted", "verified": false},
       "category": "Animal Injury or Death", "group": "Disturbing"},
      {"id": 9, "name": "there's a jump scare", "yes": 2, "no": 40, "present": false, "comments": 0,
       "severity": null, "category": null, "group": null}
     ], "attribution": {"text": "Powered by DoesTheDogDie.com", "url": "https://www.doesthedogdie.com"}}
    """
    let warnings = AdvisorySource.contentWarnings(try JSONDecoder().decode(DTDDDTO.self, from: Data(json.utf8)))
    XCTAssertEqual(warnings.present.map(\.id), [153])
    XCTAssertEqual(warnings.topics.first?.severityLabel, "Depicted")
    XCTAssertEqual(warnings.topics.first?.displayName(language: "ru"), "Гибель собаки")
    XCTAssertEqual(warnings.topics.first?.displayName(language: "en"), "A dog dies")
    XCTAssertEqual(warnings.topics.last?.displayName(language: "ru"), "There's a jump scare")
    XCTAssertEqual(warnings.url?.absoluteString, "https://www.doesthedogdie.com/media/10752")
  }

  func testWorkerAwardsWinOverTheShorterViewerKeyCopy() {
    var meta = TitleMetadata()
    meta.awards = [Award(name: "Оскар")]
    var worker = TitleMetadata()
    worker.awards = [Award(name: "Оскар", logo: URL(string: "https://x/y")), Award(name: "Ника")]
    meta.merge(worker)
    XCTAssertEqual(meta.awards.count, 2)
  }

  func testContentWarningsKeepOneCopyOfATopic() {
    let warnings = ContentWarnings(topics: [
      .init(id: 245, name: "a", yes: 3, no: 1),
      .init(id: 7, name: "b", yes: 5, no: 0),
      .init(id: 245, name: "a", yes: 9, no: 2)
    ], url: nil)
    XCTAssertEqual(warnings.topics.map(\.id), [245, 7])
    XCTAssertEqual(warnings.topics.first?.yes, 9)
  }
}
