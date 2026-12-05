#if DEBUG
//
//  DetailFixture.swift
//  Piratic
//
//  DEBUG, tvOS. `-PIRATICDetailFixture <name>` makes the app root a stack of fixture
//  titles, opened at the one named, with local stand-ins for the API, TMDB and the
//  player. The detail page itself is the real one — this only replaces what it talks
//  to — so `TVDetailPageUITests` can walk it with the remote on a simulator with no
//  session: focus on coming back from the player, episodes kino.pub does not have,
//  films in several versions.
//
//  The stand-in player writes "watched to the end" for what it was handed — locally, and
//  to the stand-in server, so the details call the page makes on coming back answers with
//  it the way kino.pub does after `marktime` — and does nothing else; Menu leaves it, the
//  way it leaves the real one.
//

import Foundation
import SwiftUI
import Synchronization
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import KinoPubBackend
import PiraticMetadata
import PiraticUI

enum DetailFixture: String, CaseIterable, Identifiable {
  /// One episode short of caught up (S2E4 unwatched); TMDB has S2E5 nine days out.
  /// Play, watch, come back: Follow is the main button and has focus.
  case awaiting
  /// Caught up on everything kino.pub has; TMDB lists eight more episodes of the same
  /// season in every state one can be in — aired long ago, 3 / 2 / 1 / 0 days ago,
  /// ahead, far ahead, undated. Follow leads: the next one has a date (in the past).
  case missing
  /// kino.pub has seasons 1–3 (6, 8 and 5 episodes; watched up to S2E3). TMDB lists 4–7 as
  /// aired (not on kino.pub: a lock) and 8 as announced (a clock), so the season line
  /// carries every status and a joined run.
  case seasonStrip
  /// A film in two named versions, the first one half-watched.
  case versions
  /// A film in three unnamed versions.
  case versionsUnnamed
  /// A finished series watched to the end: Replay leads, and keeps the focus.
  case rewatch
  /// A film with every section under the hero populated — scores from every source,
  /// reviews, a director and a cast with faces, similar titles, stills, facts (one of
  /// them a spoiler), awards, collections, and audio and subtitles in several languages.
  /// All artwork is drawn locally (`DetailFixtureArt`), so the page needs no network.
  case film
  /// The same film with two directors and a long billing, kino.pub's order not TMDB's:
  /// some of the cast are the stars, some bit parts — the page ranks them and drops the rest.
  case filmCrew
  /// A concert with a trailer: the show, a 33-minute set and three songs, one watched. The row
  /// reads Концерт · Трейлер · Don't Look Down · «+ ещё 2», which takes focus to the «Видео» rail.
  case concert

  var id: String { rawValue }

  static var isActive: Bool { DebugLaunch.detailFixture != nil }

  static var launched: DetailFixture? {
    DebugLaunch.detailFixture.flatMap(DetailFixture.init(rawValue:))
  }

  var itemID: Int {
    switch self {
    case .awaiting: 9_900_001
    case .missing: 9_900_002
    case .versions: 9_900_003
    case .versionsUnnamed: 9_900_004
    case .rewatch: 9_900_005
    case .film: 9_900_006
    case .filmCrew: 9_900_007
    case .seasonStrip: 9_900_008
    case .concert: 9_900_009
    }
  }

  var title: String {
    switch self {
    case .awaiting: "Ожидание новой серии / Awaiting the Next Episode"
    case .missing: "Нет на KinoPub / Missing Episodes"
    case .versions: "Две версии / Two Versions"
    case .versionsUnnamed: "Версии без названий / Unnamed Versions"
    case .rewatch: "Пересмотр / Rewatch"
    case .film: "Фильм со всеми секциями / Every Section"
    case .filmCrew: "Фильм: два режиссёра / Two Directors"
    case .seasonStrip: "Строка сезонов / Season Strip"
    case .concert: "Концерт / Live in Concert"
    }
  }

  private var isSeries: Bool {
    switch self {
    case .awaiting, .missing, .rewatch, .seasonStrip: true
    case .versions, .versionsUnnamed, .film, .filmCrew, .concert: false
    }
  }

  // MARK: - kino.pub payload

  /// Decoded fresh on every call, from the same JSON shape `/v1/items/{id}` answers
  /// with: episodes are classes the page writes progress into, and a second fetch must
  /// not hand back the first one's.
  func makeItem() -> MediaItem {
    var json: [String: Any] = [
      "id": itemID,
      "type": isSeries ? "serial" : "movie",
      "subtype": isSeries ? "" : "multi",
      "title": DebugLaunch.fixtureTitle ?? title,
      "year": 2024,
      "cast": "Анна Петрова, Иван Смирнов",
      "director": "Мария Иванова",
      "genres": [Any](),
      "countries": [Any](),
      "duration": ["average": 2400, "total": 2400],
      "langs": 2,
      "quality": 1080,
      "plot": "Тестовый фильм для UI-тестов страницы деталей: главная кнопка и фокус, серии, которых нет на KinoPub, версии фильма.",
      "imdb": itemID,
      "imdb_rating": 7.9,
      "kinopoisk_rating": 7.4,
      "posters": ["small": "", "medium": "", "big": "", "wide": ""],
      "finished": false,
      "in_watchlist": false,
      "subscribed": false
    ]
    if let trailer = DebugLaunch.fixtureTrailer {
      json["trailer"] = ["id": 1, "file": "", "url": trailer]
    }
    switch self {
    case .awaiting:
      json["seasons"] = [
        season(1, episodes: (1...3).map { episode(season: 1, number: $0, watched: true) }),
        season(2, episodes: (1...4).map { episode(season: 2, number: $0, watched: $0 < 4) })
      ]
    case .seasonStrip:
      // Long enough that the rail has to scroll either way of where it opens: S2E4, the
      // first unwatched after the last watched.
      json["seasons"] = [
        season(1, episodes: (1...6).map { episode(season: 1, number: $0, watched: true) }),
        season(2, episodes: DebugLaunch.fixtureOpensAt.map { opensAt in
          (1...10).map { episode(season: 2, number: $0, watched: $0 < opensAt) }
        } ?? (1...8).map { episode(season: 2, number: $0, watched: $0 < 4) }),
        season(3, episodes: (1...5).map { episode(season: 3, number: $0, watched: false) })
      ]
    case .missing:
      json["seasons"] = [
        season(1, episodes: (1...2).map { episode(season: 1, number: $0, watched: true) })
      ]
    case .versions:
      json["videos"] = [
        video(number: 1, title: "24 fps", position: 1800),
        video(number: 2, title: "48 fps", position: 0)
      ]
    case .versionsUnnamed:
      json["videos"] = (1...3).map { video(number: $0, title: "", position: 0) }
    case .concert:
      json["type"] = "concert"
      json["subtype"] = ""
      json["trailer"] = ["id": 1, "file": "", "url": "https://example.invalid/trailer.m3u8"]
      // The show, then a 33-minute set and three songs; the first song is watched already, so
      // it has no pill. Main video, Trailer, then the extras: Концерт · Трейлер ·
      // Don't Look Down · «+ ещё 2» (Counting Stars, Good Life).
      json["videos"] = [("Концерт", 5160), ("Wherever I Go - live", 200), ("Don't Look Down", 1980),
                        ("Counting Stars", 250), ("Good Life", 230)]
        .enumerated().map { index, entry in
          video(number: index + 1, title: entry.0, position: 0, duration: entry.1, watched: index == 1)
        }
      // The shapes kino.pub's hand-typed setlists come in: a timecode first, a part after a
      // dash, a long edition after one, a plain name, and one it could not name (`N/A`).
      json["tracklist"] = ["(00:00) Sexual Sportswear", "(07:14) Roche", "Autobahn - Part One",
                           "Taschenrechner / Dentaku - Part Two",
                           "Higher Love - Devotional (A Performance Filmed By Anton Corbijn)",
                           "Condemnation (Paris Mix) - Promotional Videos",
                           "MTV Documentary \"Depeche Mode Rockumentary\"", "N/A"]
        .map { ["title": $0, "artists": "", "url": ""] }
    case .rewatch:
      json["finished"] = true
      json["seasons"] = [
        season(1, episodes: (1...3).map { episode(season: 1, number: $0, watched: true) })
      ]
    case .film, .filmCrew:
      json["subtype"] = ""
      json["year"] = 2026
      json["cast"] = (self == .filmCrew ? Self.crewCast.map(\.name) : Self.filmCast.map(\.name)).joined(separator: ", ")
      json["director"] = self == .filmCrew ? "Энтони Руссо, Джо Руссо" : "Дестин Дэниел Креттон"
      json["genres"] = [["id": 4, "title": "Фантастика"], ["id": 2, "title": "Боевик"],
                        ["id": 8, "title": "Приключения"]]
      json["countries"] = [["id": 1, "title": "США"], ["id": 5, "title": "Великобритания"]]
      json["duration"] = ["average": 8400, "total": 8400]
      json["quality"] = 2160
      json["ac3"] = 1
      json["plot"] = "Питер Паркер возвращается в город, который забыл его имя.\nЧтобы вернуть себе жизнь, друзей и маску, ему придётся договориться с теми, кто давно перестал верить в героев, — и с тем, кто верит в них слишком сильно.\n\nТестовое описание для проверки раскладки страницы деталей под героем: оценки, рецензии, люди, похожие, кадры, факты, теги и технические колонки."
      json["imdb_rating"] = 6.5
      json["kinopoisk_rating"] = 6.5
      json["imdb_votes"] = 1567
      json["kinopoisk_votes"] = 1034
      json["rating"] = 126
      json["rating_votes"] = 164
      json["views"] = 730_000
      json["posters"] = DetailFixtureArt.posters(seed: 0, label: "Новый день")
      json["videos"] = [filmVideo]
    }
    do {
      let data = try JSONSerialization.data(withJSONObject: json)
      return try JSONDecoder().decode(MediaItem.self, from: data)
    } catch {
      fatalError("DetailFixture.\(rawValue) does not decode: \(error)")
    }
  }

  /// The film's one video: a 4K file, original and dubbed audio in several languages,
  /// and subtitles — enough languages that both the audio and the subtitle columns have
  /// something to fold into "N more".
  private var filmVideo: [String: Any] {
    func audio(_ index: Int, _ lang: String, kind: Int, short: String, title: String,
               author: String? = nil) -> [String: Any] {
      var entry: [String: Any] = ["id": itemID * 100 + index, "index": index, "codec": "eac3",
                                  "channels": 6, "lang": lang,
                                  "type": ["id": kind, "title": title, "short_title": short]]
      if let author { entry["author"] = ["id": index + 10, "title": author] }
      return entry
    }
    func subtitle(_ lang: String, _ url: String = "") -> [String: Any] {
      ["lang": lang, "shift": 0, "embed": url.isEmpty, "url": url]
    }
    func file(_ quality: String, _ qualityID: Int, w: Int, h: Int, codec: String) -> [String: Any] {
      ["codec": codec, "w": w, "h": h, "quality": quality, "quality_id": qualityID,
       "url": ["http": "", "hls": "", "hls4": "", "hls2": ""]]
    }
    return ["id": itemID * 10 + 1,
            "title": "",
            "thumbnail": "",
            "duration": 8400,
            "tracks": 9,
            "number": 1,
            "ac3": 1,
            "audios": [
              audio(1, "eng", kind: 6, short: "Orig", title: "Оригинал"),
              audio(2, "rus", kind: 1, short: "DUB", title: "Дубляж", author: "Мосфильм"),
              audio(3, "rus", kind: 2, short: "MVO", title: "Многоголосый", author: "Кубик в Кубе"),
              audio(4, "rus", kind: 2, short: "MVO", title: "Многоголосый", author: "Пифагор"),
              audio(5, "rus", kind: 3, short: "DVO", title: "Двухголосый", author: "Кураж-Бамбей"),
              audio(6, "rus", kind: 4, short: "VO", title: "Одноголосый", author: "Гоблин"),
              audio(7, "rus", kind: 4, short: "VO", title: "Одноголосый", author: "А. Романов"),
              audio(8, "ukr", kind: 2, short: "MVO", title: "Многоголосый", author: "Так Треба"),
              audio(9, "deu", kind: 1, short: "DUB", title: "Дубляж"),
              audio(10, "fra", kind: 1, short: "DUB", title: "Дубляж"),
              audio(11, "spa", kind: 1, short: "DUB", title: "Дубляж"),
              audio(12, "ita", kind: 1, short: "DUB", title: "Дубляж")
            ],
            "watched": 0,
            "watching": ["status": -1, "time": 0],
            "subtitles": [
              subtitle("eng", "https://subs.example/film.eng.cc.srt"),
              subtitle("eng"),
              subtitle("rus", "https://subs.example/film.rus.forced.srt"),
              subtitle("ukr"), subtitle("deu"), subtitle("fra"), subtitle("spa"), subtitle("ita")
            ],
            "files": [
              file("2160p", 4, w: 3840, h: 1600, codec: "h265"),
              file("1080p", 3, w: 1920, h: 800, codec: "h264"),
              file("720p", 2, w: 1280, h: 534, codec: "h264")
            ]]
  }

  /// Billed cast for the `film` fixture; TMDB's side of the same list is `metadata`.
  fileprivate static let filmCast: [(name: String, character: String, episodes: Int?)] = [
    ("Том Холланд", "Питер Паркер", nil),
    ("Зендея", "Эм-Джей", nil),
    ("Джейкоб Баталон", "Нед Лидс", nil),
    ("Мариса Томей", "Тётя Мэй", nil),
    ("Джон Фавро", "Хэппи Хоган", nil),
    ("Бенедикт Камбербэтч", "Доктор Стрэндж", nil)
  ]

  /// Billed cast for the `filmCrew` fixture, in *kino.pub's* order. `order` is TMDB's: the
  /// stars have the low numbers, and the first two names kino.pub lists are bit parts.
  fileprivate static let crewCast: [(name: String, character: String, order: Int)] = [
    ("Эпизод Первый", "Прохожий", 41),
    ("Эпизод Второй", "Продавец", 37),
    ("Крис Эванс", "Стив Роджерс", 0),
    ("Роберт Дауни-мл.", "Тони Старк", 1),
    ("Скарлетт Йоханссон", "Наташа Романофф", 2),
    ("Марк Руффало", "Брюс Баннер", 3),
    ("Крис Хемсворт", "Тор", 4),
    ("Джереми Реннер", "Клинт Бартон", 5),
    ("Пол Радд", "Скотт Лэнг", 6),
    ("Дон Чидл", "Джеймс Роудс", 7),
    ("Эмили ВанКэмп", "Пеппер Поттс", 12),
    ("Джош Бролин", "Танос", 8),
    ("Карен Гиллан", "Небула", 9),
    ("Бенедикт Камбербэтч", "Доктор Стрэндж", 10),
    ("Том Холланд", "Питер Паркер", 11),
    ("Эпизод Третий", "Охранник", 55)
  ]

  /// The titles `fetchSimilar` answers with — drawn posters, each a different colour.
  static func similarItems() -> [MediaItem] {
    ["Возвращение домой", "Вспышка", "Человек-паук 2", "Лига справедливости", "Новый человек-паук 2",
     "Локи", "Дальше от дома", "Нет пути домой"].enumerated().map { index, name in
      posterItem(id: 9_901_000 + index, title: name, year: 2017 + index, seed: index + 1)
    }
  }

  /// A title on a shelf: enough of a payload to draw as a poster card.
  static func posterItem(id: Int, title: String, year: Int, seed: Int) -> MediaItem {
    let json: [String: Any] = [
      "id": id, "type": "movie", "subtype": "", "title": title, "year": year,
      "cast": "", "director": "", "genres": [Any](), "countries": [Any](),
      "duration": ["average": 7200, "total": 7200], "langs": 1, "quality": 1080, "plot": "",
      "kinopoisk_rating": 6.0 + Double(seed % 5) * 0.5, "kinopoisk_votes": 1200,
      "posters": DetailFixtureArt.posters(seed: seed, label: title),
      "finished": false, "in_watchlist": false, "subscribed": false
    ]
    do {
      return try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
    } catch {
      fatalError("DetailFixture poster item does not decode: \(error)")
    }
  }

  private func season(_ number: Int, episodes: [[String: Any]]) -> [String: Any] {
    ["id": itemID * 10 + number, "title": "", "number": number,
     "watching": ["status": 0], "episodes": episodes]
  }

  private func episode(season: Int, number: Int, watched seeded: Bool) -> [String: Any] {
    let watched = seeded || DetailFixtureServer.shared.isWatched(item: itemID, season: season, video: number)
    // With the real player its Season and Up Next tabs draw these tiles.
    let real = DebugLaunch.fixtureRealPlayer
    let thumbnail: String = real || DebugLaunch.fixtureRealArt
      ? DetailFixtureArt.still(seed: season * 10 + number, label: "S\(season) E\(number)").absoluteString
      : ""
    let files: [Any] = real ? [Self.sampleFile] : []
    return ["id": itemID * 1000 + season * 100 + number,
            "title": "Серия \(number)",
            "thumbnail": thumbnail,
            "duration": 2400,
            "tracks": 1,
            "number": number,
            "ac3": 0,
            "audios": [Any](),
            "watched": watched ? 1 : 0,
            "watching": ["status": watched ? 1 : -1, "time": watched ? 2400 : 0],
            "subtitles": [Any](),
            "files": files]
  }

  /// Apple's sample stream as a kino.pub file, for `-PIRATICFixtureRealPlayer`.
  private static var sampleFile: [String: Any] {
#if os(tvOS)
    let stream = TVChannelsFixture.sampleStream
    return ["codec": "h264", "w": 1920, "h": 1080, "quality": "1080p", "quality_id": 3,
            "url": ["http": stream, "hls": stream, "hls4": stream, "hls2": stream]]
#else
    return [:]
#endif
  }

  private func video(number: Int, title: String, position: Int, duration: Int = 6000,
                     watched alreadyWatched: Bool = false) -> [String: Any] {
    let watched = alreadyWatched || DetailFixtureServer.shared.isWatched(item: itemID, season: nil, video: number)
    return ["id": itemID * 10 + number,
            "title": title,
            "thumbnail": "",
            "duration": duration,
            "tracks": 1,
            "number": number,
            "ac3": 0,
            "audios": [Any](),
            "watched": watched ? 1 : 0,
            "watching": ["status": watched ? 1 : (position > 0 ? 0 : -1), "time": watched ? duration : position],
            "subtitles": [Any](),
            "files": [Any]()]
  }

  // MARK: - TMDB

  /// What TMDB says about the title, dated from today.
  var metadata: TitleMetadata {
    var meta = TitleMetadata()
    meta.artwork.backdrop = DetailFixtureArt.backdrop(seed: 0)
    meta.attribution = [.tmdb]
    switch self {
    case .awaiting:
      meta.status = "Returning Series"
      meta.seasonSummaries = [SeasonSummary(seasonNumber: 1, episodeCount: 3),
                              SeasonSummary(seasonNumber: 2, episodeCount: 6)]
      meta.nextEpisode = EpisodeRef(seasonNumber: 2, episodeNumber: 5, airDate: Self.day(9))
    case .missing:
      meta.status = "Returning Series"
      meta.seasonSummaries = [SeasonSummary(seasonNumber: 1, episodeCount: 10)]
      meta.nextEpisode = EpisodeRef(seasonNumber: 1, episodeNumber: 8, airDate: Self.day(2))
    case .seasonStrip:
      meta.status = "Returning Series"
      meta.seasonSummaries = (1...7).map {
        SeasonSummary(seasonNumber: $0, episodeCount: 10, airDate: Self.day(-365 * (8 - $0)))
      } + [SeasonSummary(seasonNumber: 8, episodeCount: 8, airDate: Self.day(45))]
      meta.nextEpisode = EpisodeRef(seasonNumber: 8, episodeNumber: 1, airDate: Self.day(45))
    case .rewatch:
      meta.status = "Ended"
      meta.seasonSummaries = [SeasonSummary(seasonNumber: 1, episodeCount: 3)]
    case .versions, .versionsUnnamed, .concert:
      break
    case .film, .filmCrew:
      meta.tmdbId = 9_906
      meta.tmdbRating = 6.5
      meta.tmdbVotes = 25
      meta.ageRating = "12+"
      if self == .filmCrew {
        meta.cast = Self.crewCast.enumerated().map { index, member in
          CastMember(name: member.name, character: member.character,
                     department: "Acting", tmdbPersonId: 200 + index, order: member.order)
        }
      } else {
        meta.cast = Self.filmCast.enumerated().map { index, member in
          CastMember(name: member.name, character: member.character,
                     department: "Acting", tmdbPersonId: 100 + index, episodeCount: member.episodes, order: index)
        }
      }
      meta.stills = (1...6).map { index in
        let still = DetailFixtureArt.still(seed: index, label: "Кадр \(index)")
        return StillImage(url: still, previewURL: still)
      }
      meta.facts = [
        Fact(text: "Во время съёмок Том Холланд получил сотрясение мозга, из-за чего вынужден был провести несколько дней в больнице. Съёмочный процесс приостановили на несколько дней."),
        Fact(text: "Для сцены на крыше построили декорацию в натуральную величину: она весила больше шести тонн и собиралась три недели."),
        Fact(text: "Режиссёр рассказал, что финал переснимали дважды, и это один из вариантов, которого зрители не увидят.", isSpoiler: true),
        Fact(text: "В фильме больше сотни отсылок к прежним частям — съёмочная группа вела их список прямо на площадке.")
      ]
      meta.reviews = [
        Review(author: "Арсений П.", title: "Крепкое возвращение",
               body: "Фильм держит темп с первых минут и не разменивается на лишние объяснения. Хорошая работа оператора, неплохой саундтрек и главное — живой герой, за которым интересно следить.",
               sentiment: "POSITIVE", date: "2026-07-18T21:51:09",
               postedAt: Date(timeIntervalSince1970: 1_784_400_000), helpfulVotes: 12, unhelpfulVotes: 2),
        Review(author: "Lintandil", title: "",
               body: """
               [Hunter Schafer](https://app.trakt.tv/people/hunter-schafer) brings the quieter scenes to life. The film is at its best when it gives the cast room to work.

               The first half finds a rhythm of its own. The city feels like a place the characters really know, and the camera stays close enough to catch small reactions. Some of the best moments are ordinary exchanges in the street or at the kitchen table.

               The second half has a harder time holding that mood. It rushes through a few conversations that could have made the ending feel earned. There are still flashes of humour and a score that knows when to leave the scene alone.

               I kept thinking about the final shot on the way home. It leaves an open question about which choice the characters will make next. The silence at the end was worth staying for.
               """,
               sentiment: "NEUTRAL", date: "2026-07-20T12:57:52",
               postedAt: Date(timeIntervalSince1970: 1_784_600_000), helpfulVotes: 14,
               sourceId: Self.traktReviewID, source: .trakt, replyCount: 1, authorRating: 6),
        Review(author: "Мария К.", title: "Ожидала большего",
               body: "После трейлеров ждала другого. Эмоциональные сцены не складываются, шутки повторяются, а злодей остаётся набором реплик без мотивации.",
               sentiment: "NEGATIVE", date: "2026-07-22T09:12:40",
               postedAt: Date(timeIntervalSince1970: 1_784_800_000), helpfulVotes: 3, unhelpfulVotes: 9)
      ]
      meta.reviewsSummary = ReviewsSummary(total: 11, positive: 7, negative: 1, neutral: 3)
      meta.awards = [Award(name: "Золотая малина", nominationName: "Худший сиквел", year: 2027, won: false),
                     Award(name: "Сатурн", nominationName: "Лучший фильм о супергероях", year: 2027, won: true)]
    }
    return meta
  }

  func schedule(season: Int) -> [EpisodeSchedule] {
    let days: [Int?]
    switch (self, season) {
    case (.awaiting, 1): days = [-120, -113, -106]
    case (.awaiting, 2): days = [-30, -23, -16, -9, 9, nil]
    // E1–E2 on kino.pub; E3 aired long ago; E4…E7 three days ago to today; E8 in two
    // days, E9 in twenty; E10 undated.
    case (.missing, 1): days = [-514, -507, -500, -3, -2, -1, 0, 2, 20, nil]
    case (.rewatch, 1): days = [-400, -393, -386]
    default: return []
    }
    return days.enumerated().map { index, day in
      EpisodeSchedule(episodeNumber: index + 1,
                      seasonNumber: season,
                      name: "Серия \(index + 1)",
                      airDate: day.map(Self.day))
    }
  }

  /// Every season's TMDB-shaped schedule, for the page to seed Follow / holes
  /// before `loadExternalMetadata` answers (that call is a Task, so the first
  /// paint would otherwise default-focus Play).
  var allSchedules: [EpisodeSchedule] {
    switch self {
    case .awaiting: schedule(season: 1) + schedule(season: 2)
    case .missing, .rewatch: schedule(season: 1)
    default: []
    }
  }

  private static func day(_ offset: Int) -> Date {
    Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date()
  }

  // MARK: - Services

  private static let traktReviewID = 9_902_031

  /// The app's context with the API, TMDB and the account actions swapped for local
  /// ones. Everything else — stores, player session, downloads — is the real thing.
  static func context(replacingServicesOf base: AppContext) -> AppContext {
    var context = base
    context.contentService = VideoContentServiceMock(
      // A Similar cover opens a page of its own — its own picture, the same shelf of Similar —
      // so the remote can go title → title as deep as it likes.
      details: { id in
        DetailFixture.allCases.first { $0.itemID == id }?.makeItem()
          ?? DetailFixture.similarItems().first { $0.id == id }
      },
      similar: { id in
        // `.awaiting` too: a season rail with a shelf under it, where Down from the
        // episodes has to reach the posters (the dead end of 2026-11-05).
        [.film, .filmCrew, .awaiting].contains(DetailFixture.allCases.first { $0.itemID == id })
          || DetailFixture.similarItems().contains { $0.id == id }
          ? DetailFixture.similarItems() : nil
      },
      // The lead's other films and the director's are different shelves — a page whose three
      // groups of Similar are all there to be looked at.
      personItems: { filter in
        let titles = DetailFixture.similarItems()
        if filter.person?.role == .director {
          return titles.suffix(4).enumerated().map { index, item in
            DetailFixture.posterItem(id: 9_903_000 + index, title: item.title, year: item.year, seed: index + 3)
          }
        }
        return titles.prefix(5).enumerated().map { index, item in
          DetailFixture.posterItem(id: 9_902_000 + index, title: item.title, year: item.year, seed: index + 9)
        }
      }
    )
    context.actionsService = UserActionsServiceMock()
    context.collectionsService = CollectionsServiceMock()
    context.metadataService = MetadataService(sources: [DetailFixtureMetadataSource()])
    context.traktRepliesService = TraktRepliesServiceMock(repliesByComment: [
      traktReviewID: [
        TraktCommentReply(id: 9_902_032, author: "FrameByFrame", text: "That last shot stayed with me too.",
                          postedAt: Date(timeIntervalSince1970: 1_784_686_400))
      ]
    ])
    return context
  }
}

/// kino.pub's memory of what was watched, as far as the fixtures need it: the stand-in
/// player marks, the next details payload carries it.
final class DetailFixtureServer: Sendable {
  static let shared = DetailFixtureServer()

  private let watched = Mutex<Set<String>>([])

  func markWatched(item: Int, season: Int?, video: Int?) {
    watched.withLock { _ = $0.insert(Self.key(item, season, video)) }
  }

  func isWatched(item: Int, season: Int?, video: Int?) -> Bool {
    watched.withLock { $0.contains(Self.key(item, season, video)) }
  }

  private static func key(_ item: Int, _ season: Int?, _ video: Int?) -> String {
    "\(item)/\(season ?? 0)/\(video ?? 0)"
  }
}

/// TMDB, as far as the fixtures need it.
struct DetailFixtureMetadataSource: MetadataSource {
  var id: MetadataSourceID { .tmdb }
  var isConfigured: Bool { true }

  func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    DetailFixture.allCases.first { $0.itemID == identity.kinopubId }?.metadata
  }

  func schedule(for identity: MediaIdentity, season: Int) async throws -> [EpisodeSchedule] {
    DetailFixture.allCases.first { $0.itemID == identity.kinopubId }?.schedule(season: season) ?? []
  }
}

// MARK: - Root

/// The fixture titles as a list, on a stack of its own, opened at the launched one.
struct DetailFixtureRoot: View {
  /// The app's own navigation state, so what routes through it — the player's *Go to Show*
  /// (`PlayerView.goToTitle`) — moves this stack too.
  @Environment(NavigationState.self) private var navigationState
  @State private var tab = 0

  private var pathBinding: Binding<[Route]> { navigationState.path(for: navigationState.selectedTab) }
  private var path: [Route] {
    get { pathBinding.wrappedValue }
    nonmutating set { pathBinding.wrappedValue = newValue }
  }

  var body: some View {
#if os(tvOS)
    if DebugLaunch.fixtureInTabs {
      // Under the real tab bar, as in the shipped app.
      TabView(selection: $tab) {
        Tab(value: 0) { stack } label: { Text("Watch Now") }
        Tab(value: 1) { Color.clear } label: { Text("Movies") }
      }
      .tabViewStyle(.tabBarOnly)
      .pageBackdropStage(front: Route.backdropFront(of: path), live: Route.backdropKeys(in: path))
    } else {
      stack
        .pageBackdropStage(front: Route.backdropFront(of: path), live: Route.backdropKeys(in: path))
    }
#else
    stack.overlay(alignment: .bottomTrailing) {
      if ProcessInfo.processInfo.arguments.contains("-PIRATICMeasureDetailScroll") { DetailScrollMeter() }
    }
#endif
  }

  private var stack: some View {
    NavigationStack(path: pathBinding) {
      VStack(alignment: .leading, spacing: 24) {
        ForEach(DetailFixture.allCases) { fixture in
          Button(fixture.title) {
            path.append(.details(fixture.makeItem()))
          }
          .accessibilityIdentifier("piratic.fixture.\(fixture.rawValue)")
        }
      }
      .padding(80)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .appRouteDestinations()
    }
    // What the real tabs hand down (`TabsNavigationView`): the same rails, and the hook
    // the TVUIKit ones push through rather than a `NavigationLink`.
    .environment(\.usesTVUIKitPosters, FeatureFlags.tvUIKitPosters)
    .environment(\.mediaNavigation) { value in
      if let route = value as? Route {
        path.append(route)
      }
    }
    .task {
      guard path.isEmpty, let start = DetailFixture.launched else { return }
      path = [.details(start.makeItem())]
    }
  }
}

#if !os(tvOS)
/// UI-test readout of distinct vertical offsets observed on display-link callbacks.
/// Publish once per gesture, keeping observation out of the scrolling view hierarchy.
struct DetailScrollMeter: View {
  @State private var sampler = Sampler()

  var body: some View {
    Text(verbatim: sampler.result)
      .font(.caption2.monospacedDigit())
      .accessibilityIdentifier("piratic.detail.scrollSample")
      .allowsHitTesting(false)
      .onAppear { sampler.start() }
      .onDisappear { sampler.stop() }
  }

  @MainActor @Observable
  fileprivate final class Sampler: NSObject {
    var result = "Waiting for vertical scroll"
#if os(macOS)
    typealias NativeView = NSView
    typealias NativeScroll = NSScrollView
#else
    typealias NativeView = UIView
    typealias NativeScroll = UIScrollView
#endif
    @ObservationIgnored private weak var scroll: NativeScroll?
    private func verticalScroll(in view: NativeView) -> NativeScroll? {
      if let scroll = view as? NativeScroll {
#if os(macOS)
        if (scroll.documentView?.bounds.height ?? 0) > scroll.contentView.bounds.height + 10 { return scroll }
#else
        if scroll.contentSize.height > scroll.bounds.height + 10 { return scroll }
#endif
      }
      for child in view.subviews {
        if let scroll = verticalScroll(in: child) { return scroll }
      }
      return nil
    }
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var previousY: CGFloat = 0
    @ObservationIgnored private var first = 0.0
    @ObservationIgnored private var last = 0.0
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var largestGap = 0.0

    func start() {
      stop()
      scroll = nil
#if os(macOS)
      link = NSScreen.main?.displayLink(target: self, selector: #selector(sample(_:)))
#else
      link = CADisplayLink(target: self, selector: #selector(sample(_:)))
#endif
      link?.add(to: .main, forMode: .common)
    }

    func stop() { link?.invalidate(); link = nil }

    @objc private func sample(_ link: CADisplayLink) {
#if os(macOS)
      if scroll == nil, let root = NSApp.keyWindow?.contentView { scroll = verticalScroll(in: root) }
      guard let y = scroll?.contentView.bounds.origin.y else { return }
#else
      if scroll == nil, let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
        scroll = verticalScroll(in: root)
      }
      guard let y = scroll?.contentOffset.y else { return }
#endif
      let now = link.timestamp
      if y != previousY {
        if changes == 0 { first = now; largestGap = 0 }
        else { largestGap = max(largestGap, now - last) }
        previousY = y
        changes += 1
        last = now
      } else if changes > 0, now - last > 0.35 {
        if changes > 1 {
          result = String(format: "%.1f fps, %.1f ms maximum gap (%d updates)",
                          Double(changes - 1) / (last - first), largestGap * 1000, changes)
        }
        changes = 0
      }
    }
  }
}
#endif

#if os(tvOS)
// MARK: - Library

/// `-PIRATICLibraryFixture YES`: the Library as a signed-in account has it — sidebar, the
/// page, the grid of Subscriptions — on a stand-in API. The Library itself is the real one;
/// only what it talks to, and the account's state, is replaced, so a shot of it is what the
/// shipped app draws for these titles: a title, and under it how many episodes are left.
enum LibraryFixture {
  static var isActive: Bool { DebugLaunch.libraryFixture }

  /// The app's context with the API swapped for one that lists `subscriptions`.
  static func context(replacingServicesOf base: AppContext) -> AppContext {
    var context = base
    context.contentService = VideoContentServiceMock(watchingSerials: { subscribedOnly in
      subscribedOnly ? subscriptions : unfinished
    }, watchingMovies: { films }, bookmarks: { folders }, bookmarkItems: { folderItems(id: $0, page: $1) },
       history: { history(page: $0) })
    context.actionsService = UserActionsServiceMock()
    return context
  }

  /// Series watched to the end while the fixture runs (`-PIRATICFixtureWatchOutAfter`).
  static let caughtUp = FixtureIDs()

  /// Followed series: how far through, how many waiting. Two are caught up, one is a single
  /// episode behind, one has a long title.
  static var subscriptions: [WatchingItem] {
    let rows: [(title: String, total: Int, watched: Int)] = [
      ("Дом Дракона / House of the Dragon", 18, 16), ("Медведь / The Bear", 28, 28),
      ("Андор / Andor", 24, 12), ("Мистер и миссис Смит / Mr. & Mrs. Smith", 8, 7),
      ("Пингвин / The Penguin", 8, 8), ("Фоллаут / Fallout", 16, 4),
      ("Неблагодарные с острова очень длинное название / Ungrateful", 10, 0), ("Разделение / Severance", 19, 10),
      ("Тед Лассо / Ted Lasso", 34, 31), ("Ривердейл / Riverdale", 137, 100),
      ("Звёздный путь: Странные новые миры / Strange New Worlds", 30, 20), ("Чернобыль / Chernobyl", 5, 5)
    ]
    return rows.enumerated().map { index, row in
      let id = 9_903_000 + index
      let watched = caughtUp.contains(id) ? row.total : row.watched
      return WatchingItem(id: id, type: "serial", title: row.title,
                          posters: posters(seed: index + 60, label: row.title),
                          total: row.total, watched: watched, new: row.total - watched)
    }
  }

  /// `subscribed=0`: every series with episodes left — the followed ones that are not
  /// caught up, then series the account never followed (what Continue shows).
  static var unfinished: [WatchingItem] {
    let others: [(title: String, total: Int, watched: Int)] = [
      ("Укрытие / Silo", 30, 12), ("Пантеон / Pantheon", 16, 12),
      ("Академия «Амбрелла» / The Umbrella Academy", 36, 6)
    ]
    let unfollowed = others.enumerated().map { index, row in
      WatchingItem(id: 9_904_000 + index, type: "serial", title: row.title,
                   posters: posters(seed: index + 80, label: row.title),
                   total: row.total, watched: row.watched, new: row.total - row.watched)
    }
    return subscriptions.filter { ($0.unwatchedCount ?? 0) > 0 } + unfollowed
  }

  /// Unfinished films (`/v1/watching/movies`), as Continue lists them first.
  static var films: [WatchingItem] {
    ["Тихая жизнь / Quiet Life", "Животные / Animals"].enumerated().map { index, title in
      WatchingItem(id: 9_908_000 + index, type: "movie", title: title,
                   posters: posters(seed: index + 90, label: title))
    }
  }

  /// Bookmark folders: a short name, and one too long for the sidebar to hug.
  static var folders: [Bookmark] {
    let now = Int(Date().timeIntervalSince1970)
    return [
      Bookmark(id: 9_906_001, title: "Вечером", views: 0, count: "4", created: now, updated: now),
      Bookmark(id: 9_906_002, title: "Посмотреть с друзьями на выходных когда-нибудь", views: 0,
               count: "70", created: now, updated: now - 60)
    ] + (0..<UserDefaults.standard.integer(forKey: "PIRATICLibraryFixtureExtraFolders")).map {
      Bookmark(id: 9_906_100 + $0, title: "Папка \($0 + 1)", views: 0, count: "\(($0 % 3) * 9 + 2)",
               created: now, updated: now - 120 - $0)
    }
  }

  /// A folder's titles, twenty to a page; past the last page kino.pub answers the last page
  /// again, so this does too.
  static func folderItems(id: String, page: Int) -> BookmarkFolderItemsData {
    let total = folders.first { "\($0.id)" == id }.flatMap { Int($0.count) } ?? 0
    let perPage = 20
    let pages = max(1, (total + perPage - 1) / perPage)
    let current = min(page, pages)
    let start = (current - 1) * perPage
    let ids = start..<min(start + perPage, total)
    return BookmarkFolderItemsData(items: ids.map { MediaItem.mock(id: 9_907_000 + (Int(id) ?? 0) % 10 * 1_000 + $0) },
                                   pagination: Pagination(total: pages, current: current, perpage: perPage))
  }

  /// History: episodes of the followed series, a few hours apart, twenty to a page over
  /// three pages — a grid of wide cards under day headings that keeps paging.
  static func history(page: Int) -> HistoryData {
    let perPage = 20, pages = 3
    let now = Int(Date().timeIntervalSince1970)
    let series = subscriptions
    let entries = (0..<perPage).map { offset -> HistoryEntry in
      let index = (page - 1) * perPage + offset
      let show = series[index % series.count]
      return HistoryEntry(item: .init(id: show.id, type: show.type, title: show.title, posters: show.posters),
                          media: .init(id: 9_905_000 + index, number: index / series.count + 1, snumber: 1,
                                       duration: 50 * 60),
                          time: Double((10 + offset * 2) * 60),
                          lastSeen: now - index * 4 * 3_600)
    }
    return HistoryData.mock(data: page <= pages ? entries : [],
                            pagination: Pagination(total: pages, current: page, perpage: perPage))
  }

  /// What kino.pub sends as `posters`: drawn locally, or from the CDN with `-PIRATICFixtureRealArt`.
  private static func posters(seed: Int, label: String) -> Posters {
    let json: [String: Any] = DebugLaunch.fixtureRealArt
      ? ["small", "medium", "big", "wide"].reduce(into: [String: Any]()) {
          // `wide` is its own picture on the CDN, as a signed-in session gets it.
          $0[$1] = "https://m.staticpop.net/poster/item/\($1 == "wide" ? "wide" : "big")/\(10681 + seed).jpg"
        }
      : DetailFixtureArt.posters(seed: seed, label: label)
    do {
      return try JSONDecoder().decode(Posters.self, from: JSONSerialization.data(withJSONObject: json))
    } catch {
      fatalError("LibraryFixture posters do not decode: \(error)")
    }
  }
}

/// Ids the stand-in API reads from any thread.
final class FixtureIDs: Sendable {
  private let ids = Mutex<Set<Int>>([])

  func insert(_ id: Int) { ids.withLock { _ = $0.insert(id) } }
  func contains(_ id: Int) -> Bool { ids.withLock { $0.contains(id) } }
}

/// The real Library, signed in, on the stand-in API, with a store of its own that is never
/// written to the app's disk cache.
struct LibraryFixtureRoot: View {
  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(\.appContext) private var appContext

  @MainActor private static let authState: AuthState = {
    let state = AuthState(authService: AuthorizationServiceMock(), accessTokenService: AccessTokenServiceMock())
    state.userState = .authorized
    return state
  }()
  /// A viewer, as production has: `cards(_:)` lays state over every title, and
  /// Following's episode count must survive that overlay.
  @MainActor private static let store = ContentStore(
    disk: RowSnapshotStore(directory: FileManager.default.temporaryDirectory
      // A new directory every launch: the fixture starts from what its API says, never
      // from what a previous run cached.
      .appendingPathComponent("PiraticLibraryFixture-\(UUID().uuidString)", isDirectory: true)),
    viewer: ViewerStateReaderMock())

  @State private var tab = 1
  /// Owned here so the fixture can refetch it the way the Library does back from the player.
  @StateObject private var catalog = LibrarySectionCatalog(contentService: AppContext.shared.contentService,
                                                           authState: LibraryFixtureRoot.authState,
                                                           errorHandler: ErrorHandler(),
                                                           store: LibraryFixtureRoot.store)

  var body: some View {
    content
      .task {
        guard let delay = DebugLaunch.fixtureWatchOutAfter else { return }
        try? await Task.sleep(for: .seconds(delay))
        // Андор: its last new episode watched, as the player reports it.
        LibraryFixture.caughtUp.insert(9_903_002)
        await catalog.refresh()
      }
  }

  @ViewBuilder
  private var content: some View {
    if DebugLaunch.fixtureInTabs {
      // Under the real tab bar, as in the shipped app: Up from the page reaches it, and
      // Left / Right there switch away from the Library and back.
      TabView(selection: $tab) {
        Tab(value: 0) { Color.clear } label: { Text("Watch Now") }
        Tab(value: 1) { shell } label: { Text("Library") }
      }
      .tabViewStyle(.tabBarOnly)
    } else {
      shell
    }
  }

  private var shell: some View {
    LibraryShellView(
      model: LibraryModel(contentService: appContext.contentService,
                          actionsService: appContext.actionsService,
                          authState: Self.authState,
                          errorHandler: errorHandler,
                          store: Self.store,
                          defaults: Self.defaults),
      catalog: catalog
    )
  }

  /// The fixture's own suite, emptied once per launch: every run opens where a first
  /// launch does (Following). The section a walk left selected was remembered into the
  /// next run — `folder:9906002` from the TVMenuBack walks, and
  /// testLibraryFollowingSaysHowManyEpisodesAreLeft found a folder instead of Following.
  private static let defaults: UserDefaults = {
    let name = "PiraticLibraryFixture"
    guard let suite = UserDefaults(suiteName: name) else { return .standard }
    suite.removePersistentDomain(forName: name)
    return suite
  }()
}

// MARK: - Player

/// Stands in for the player: records what it was handed as watched to the end, the way
/// the real one does at the credits, and waits for Menu.
struct DetailFixturePlayer: View {
  let item: any PlayableItem
  let mode: WatchMode

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      // Something focusable, so Menu has a responder to travel up from.
      Button(caption) {}
        .accessibilityIdentifier("piratic.fixture.player")
    }
    .onAppear(perform: finish)
  }

  private var caption: String {
    let meta = item.metadata
    return "Fixture player · item \(meta.id) · season \(meta.season ?? 0) · video \(meta.video ?? 0)"
  }

  private func finish() {
    guard mode == .media else { return }
    let duration = (item as? Episode)?.duration ?? (item as? PlaybackVariant)?.duration ?? 3600
    DetailFixtureServer.shared.markWatched(item: item.metadata.id,
                                           season: item.metadata.season,
                                           video: item.metadata.video)
    AppContext.shared.localProgressStore.recordFinished(
      mediaId: item.metadata.id,
      duration: Double(duration),
      season: item.metadata.season,
      episode: item.metadata.video
    )
  }
}
#endif
// MARK: - Art

/// Artwork for the fixtures, drawn on first use into the temporary directory: a colour
/// wash per seed with the title across it. Local files, so a fixture page paints
/// every poster, still and portrait without a network — and the colours differ per
/// seed, so a screenshot shows which cell is which.
enum DetailFixtureArt {
  private enum Shape {
    case poster, wide, still

    var size: CGSize {
      switch self {
      case .poster: CGSize(width: 520, height: 780)
      case .wide: CGSize(width: 1280, height: 720)
      case .still: CGSize(width: 640, height: 360)
      }
    }
  }

  /// A kino.pub `posters` object. With `-PIRATICFixtureRealArt`, kino.pub's own CDN pictures
  /// (500×750 posters, 1920×1080 `wide`, as a signed-in session gets them), so scrolling is
  /// measured with real decode sizes rather than small drawn tiles.
  static func posters(seed: Int, label: String) -> [String: Any] {
    if DebugLaunch.fixtureRealArt {
      let poster = cdn(.poster, seed: seed).absoluteString
      return ["small": poster, "medium": poster, "big": poster, "wide": cdn(.wide, seed: seed).absoluteString]
    }
    let poster = url(.poster, seed: seed, label: label).absoluteString
    return ["small": poster, "medium": poster, "big": poster,
            "wide": url(.wide, seed: seed, label: label).absoluteString]
  }

  static func still(seed: Int, label: String) -> URL {
    DebugLaunch.fixtureRealArt ? cdn(.wide, seed: seed + 20) : url(.still, seed: seed + 20, label: label)
  }

  /// The hero's backdrop: only with real art (the drawn page has none, as a title without
  /// TMDB pictures).
  static func backdrop(seed: Int) -> URL? {
    DebugLaunch.fixtureRealArt ? cdn(.wide, seed: seed) : nil
  }

  private static func cdn(_ shape: Shape, seed: Int) -> URL {
    URL(string: "https://m.staticpop.net/poster/item/\(shape == .poster ? "big" : "wide")/\(10681 + seed).jpg")!
  }

  private static func url(_ shape: Shape, seed: Int, label: String) -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("piratic-fixture-art", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("\(shape)-\(seed).png")
    if !FileManager.default.fileExists(atPath: file.path) {
      try? draw(shape, seed: seed, label: label).write(to: file)
    }
    return file
  }

  private static func draw(_ shape: Shape, seed: Int, label: String) -> Data {
    let size = shape.size
    let hue = CGFloat((seed * 47) % 360) / 360
#if os(macOS)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor(calibratedHue: hue, saturation: 0.62, brightness: 0.78, alpha: 1).setFill()
    NSBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
#else
    let top = UIColor(hue: hue, saturation: 0.62, brightness: 0.78, alpha: 1)
    let bottom = UIColor(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.32, alpha: 1)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
      let cg = context.cgContext
      let colors = [top.cgColor, bottom.cgColor] as CFArray
      if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
        cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width * 0.4, y: size.height), options: [])
      }
      let font = UIFont.systemFont(ofSize: size.height * (shape == .poster ? 0.075 : 0.11), weight: .heavy)
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = .center
      let attributes: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: UIColor.white, .paragraphStyle: paragraph
      ]
      let box = CGRect(x: size.width * 0.08, y: size.height * (shape == .poster ? 0.62 : 0.3),
                       width: size.width * 0.84, height: size.height * 0.34)
      (label as NSString).draw(with: box, options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
    }
#endif
  }
}
#endif
