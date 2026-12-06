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

  func testTheRecordReads() throws {
    let json = #"""
    {"artist":null,"members":[],"event":null,"setlist":null,"tracks":[],
     "release":{"mbid":"fe51","title":"Live in Mexico City","type":"Album","secondary":["Live"],"date":"2026-11-20",
       "musicbrainz":"https://musicbrainz.org/release-group/fe51","cover":"https://coverartarchive.org/x-500.jpg",
       "metacritic":{"url":"https://www.metacritic.com/music/x/y/","score":82,"votes":12},
       "discogs":{"url":"https://www.discogs.com/master/4413759","average":4.5,"votes":12,"have":50,"want":9},
       "musicbrainz_rating":null,"listenbrainz":{"listens":87,"listeners":34},
       "spotify":{"url":"https://open.spotify.com/album/2W","popularity":61},
       "video":{"url":"https://www.youtube.com/watch?v=n0FdkbeiThs","id":"n0FdkbeiThs","title":"SLIFT","channel":"KEXP","seconds":2767,"views":486934,"likes":15451},
       "links":{"allmusic":"https://www.allmusic.com/album/mw0004891647","rateyourmusic":null,"discogs":null,"apple_music":null,"bandcamp":null,"wikidata":null},
       "audiodb":{"url":"https://www.theaudiodb.com/album/2115888","cdart":null,"back":null,"score":{"value":8.4,"votes":6,"url":"https://www.theaudiodb.com/album/2115888"}}}}
    """#
    let music = try JSONDecoder().decode(ConcertMusicDTO.self, from: Data(json.utf8)).model
    let release = try XCTUnwrap(music.release)
    XCTAssertTrue(release.isLive)
    XCTAssertEqual(release.metacriticRating?.kind, .metacritic)
    XCTAssertEqual(release.metacriticRating?.value, 82)
    XCTAssertEqual(release.discogs?.value, 4.5)
    XCTAssertNil(release.musicBrainzRating, "the worker sends none below five votes")
    XCTAssertEqual(release.listens, 87)
    XCTAssertEqual(release.video?.views, 486934)
    XCTAssertEqual(release.audioDB?.value, 8.4)
    XCTAssertEqual(release.audioDB?.votes, 6)
    XCTAssertEqual(music.links.map(\.name), ["Spotify", "Discogs", "YouTube", "AllMusic", "TheAudioDB"])
  }

  func testABrokenRecordKeepsTheRest() throws {
    let json = #"{"artist":{"name":"Slift"},"members":[],"event":null,"setlist":null,"tracks":[],"release":{"title":"X","video":{"url":42}}}"#
    let music = try JSONDecoder().decode(ConcertMusicDTO.self, from: Data(json.utf8)).model
    XCTAssertEqual(music.artist?.name, "Slift")
    XCTAssertNil(music.release)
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
    XCTAssertEqual(key.utf8.count, "concertMusic/3/".utf8.count + 64)
    XCTAssertEqual(key, ConcertMusicClient.cacheKey(long.items))
    XCTAssertNotEqual(key, ConcertMusicClient.cacheKey(short.items))
    let glued = ConcertMusicQuery(artist: "A", show: nil, year: nil, tracks: ["Intro&track=Finale"])
    let split = ConcertMusicQuery(artist: "A", show: nil, year: nil, tracks: ["Intro", "Finale"])
    XCTAssertNotEqual(ConcertMusicClient.cacheKey(glued.items), ConcertMusicClient.cacheKey(split.items))
  }
}
