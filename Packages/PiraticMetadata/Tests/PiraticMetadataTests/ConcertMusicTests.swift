import XCTest
@testable import PiraticMetadata

/// `/v1/music/concert` as the worker writes it (piratic-watch src/music.js, its tests' Cradle
/// of Filth answer), read into the page's model.
final class ConcertMusicTests: XCTestCase {
  private let body = #"""
  {"artist":{"name":"Cradle of Filth","mbid":"a9e3","type":"group","country":"GB","image":"https://commons.wikimedia.org/wiki/Special:FilePath/C.jpg?width=500","name_ru":null,
    "links":{"musicbrainz":"https://musicbrainz.org/artist/a9e3","setlistfm":"https://www.setlist.fm/setlists/cof.html","apple_music":"https://music.apple.com/us/artist/cradle-of-filth/2190","spotify":"https://open.spotify.com/artist/0Z"}},
   "members":[{"name":"Dani Filth","name_ru":"Дэни Филт","mbid":"1111","roles":["lead vocals"],"begin":"1991","end":null,"current":true,"image":"https://commons.wikimedia.org/wiki/Special:FilePath/D.jpg?width=500","musicbrainz":"https://musicbrainz.org/artist/1111"},
              {"name":"Paul Allender","name_ru":null,"mbid":"2222","roles":["guitar"],"begin":"1992","end":"2014","current":false,"image":null}],
   "event":{"mbid":"62ad","name":"Graspop Metal Meeting 2026","date":"2026-06-18","place":"Festivalpark","area":"Dessel","musicbrainz":"https://musicbrainz.org/event/62ad","songs":["To Live Deliciously"]},
   "setlist":{"url":"https://www.setlist.fm/setlist/cof/2026/b.html","date":"2026-06-18","venue":"Festivalpark","city":"Dessel","country":"BE","tour":null,"songs":[{"name":"To Live Deliciously","cover":null,"info":null}]},
   "tracks":[null,{"title":"To Live Deliciously","album":"The Screaming of the Valkyries","year":2025,"artwork":"https://is1-ssl.mzstatic.com/x/600x600bb.jpg","apple_music":"https://music.apple.com/us/album/x/1?i=19","preview":null,"duration_ms":300000}]}
  """#

  func testTheAnswerReads() throws {
    let music = try JSONDecoder().decode(ConcertMusicDTO.self, from: Data(body.utf8)).model
    XCTAssertEqual(music.artist?.kind, .group)
    XCTAssertEqual(music.members.map(\.name), ["Dani Filth", "Paul Allender"])
    XCTAssertEqual(music.members.first?.localizedName, "Дэни Филт")
    XCTAssertTrue(music.members[0].isCurrent)
    XCTAssertEqual(music.members[1].end, "2014")
    XCTAssertEqual(music.songs.count, 2)
    XCTAssertNil(music.songs[0], "lines up with the app's songs by index")
    XCTAssertEqual(music.songs[1]?.album, "The Screaming of the Valkyries")
    XCTAssertEqual(music.songs[1]?.artwork?.absoluteString, "https://is1-ssl.mzstatic.com/x/600x600bb.jpg")
    XCTAssertEqual(music.setlist?.songs, ["To Live Deliciously"])
  }

  func testLinksPutTheShowFirst() throws {
    let music = try JSONDecoder().decode(ConcertMusicDTO.self, from: Data(body.utf8)).model
    XCTAssertEqual(music.links.map(\.name),
                   ["setlist.fm", "MusicBrainz", "MusicBrainz · Cradle of Filth", "Apple Music", "Spotify"])
    XCTAssertEqual(music.links.first?.url.absoluteString, "https://www.setlist.fm/setlist/cof/2026/b.html")
    XCTAssertEqual(music.links[1].url.absoluteString, "https://musicbrainz.org/event/62ad")
  }

  func testAnEmptyAnswerReads() throws {
    let music = try JSONDecoder().decode(ConcertMusicDTO.self,
                                         from: Data(#"{"artist":null,"members":[],"event":null,"setlist":null,"tracks":[null]}"#.utf8)).model
    XCTAssertNil(music.artist)
    XCTAssertTrue(music.links.isEmpty)
    XCTAssertEqual(music.songs.count, 1)
  }

  func testTheQuerySendsEverySongInOrder() {
    let query = ConcertMusicQuery(artist: "Cradle of Filth", show: "Graspop Metal Meeting", year: 2026,
                                  tracks: ["Intro", "", "Demagoguery"])
    XCTAssertEqual(query.items.map(\.name), ["artist", "show", "year", "track", "track", "track"])
    XCTAssertEqual(query.items.compactMap(\.value).suffix(3), ["Intro", "", "Demagoguery"])
  }

  func testTheCacheKeyStaysShortForALongSetList() {
    let long = ConcertMusicQuery(artist: "Cradle of Filth", show: "Graspop 2026", year: 2026,
                                 tracks: (1...80).map { "A rather long song name number \($0)" })
    let short = ConcertMusicQuery(artist: "Cradle of Filth", show: "Graspop 2026", year: 2026,
                                  tracks: ["Intro"])
    let key = ConcertMusicClient.cacheKey(long.items)
    XCTAssertEqual(key.utf8.count, "concertMusic/1/".utf8.count + 64)
    XCTAssertEqual(key, ConcertMusicClient.cacheKey(long.items))
    XCTAssertNotEqual(key, ConcertMusicClient.cacheKey(short.items))
    let glued = ConcertMusicQuery(artist: "A", show: nil, year: nil, tracks: ["Intro&track=Finale"])
    let split = ConcertMusicQuery(artist: "A", show: nil, year: nil, tracks: ["Intro", "Finale"])
    XCTAssertNotEqual(ConcertMusicClient.cacheKey(glued.items), ConcertMusicClient.cacheKey(split.items))
  }
}
