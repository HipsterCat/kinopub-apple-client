//
//  TitleCharactersTests.swift
//
//  The worker's `/v1/characters` answer (`workers/tmdb-proxy/src/characters.js`) and the
//  TMDB voice-cast fallback.
//

import XCTest
@testable import PiraticMetadata

final class TitleCharactersTests: XCTestCase {
  func testDecodesWorkerAnswer() throws {
    let json = #"{"source":"mal","characters":[{"name":"Edward Elric","name_ru":"Эдвард Элрик","image":"https://cdn.myanimelist.net/images/characters/9/ed.jpg","main":true,"mal":11,"voices":[{"name":"Romi Park","name_ru":"Роми Пак","lang":"ja","mal":2}]}]}"#
    let dto = try JSONDecoder().decode(CharactersDTO.self, from: Data(json.utf8))
    let ed = try XCTUnwrap(dto.titleCharacters.first)
    XCTAssertEqual(ed.id, "mal.11")
    XCTAssertEqual(ed.localizedName, "Эдвард Элрик")
    XCTAssertTrue(ed.isMain)
    XCTAssertEqual(ed.voice?.localizedName, "Роми Пак")
    XCTAssertEqual(ed.voice?.language, "ja")
  }

  func testVoiceMatchesCastForRussianNameAndTMDBId() {
    let character = TitleCharacter(id: "tvdb.6", name: "Homer Simpson",
                                   voices: [VoiceCredit(name: "Dan Castellaneta")])
    let cast = [CastMember(name: "Дэн Кастелланета", localizedName: "Dan Castellaneta",
                           photo: URL(string: "https://img/dan.jpg"), tmdbPersonId: 198)]
    let voice = TitleCharacter.matched([character], cast: cast).first?.voice
    XCTAssertEqual(voice?.localizedName, "Дэн Кастелланета")
    XCTAssertEqual(voice?.tmdbPersonId, 198)
    XCTAssertEqual(voice?.photo?.absoluteString, "https://img/dan.jpg")
  }

  func testVoiceCastFallbackDropsVoiceTag() {
    let cast = [
      CastMember(name: "Том Хэнкс", localizedName: "Tom Hanks", character: "Woody (voice)", department: "Acting", tmdbPersonId: 31),
      CastMember(name: "Тим Аллен", localizedName: "Tim Allen", character: "Buzz Lightyear / Toy (voice)", department: "Acting"),
      CastMember(name: "Кто-то", character: nil, department: "Acting"),
    ]
    let list = TitleCharacter.fromVoiceCast(cast)
    XCTAssertEqual(list.map(\.name), ["Woody", "Buzz Lightyear"])
    XCTAssertEqual(list.first?.voice?.name, "Tom Hanks")
    XCTAssertEqual(list.first?.voice?.localizedName, "Том Хэнкс")
    XCTAssertEqual(list.first?.voice?.tmdbPersonId, 31)
  }
}
