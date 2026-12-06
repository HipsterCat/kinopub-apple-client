# Concert music: song covers, line-up, event, setlist.fm

What a concert page's set list covers, its «Состав» rail and the music pages in «Перейти в» are
made from (Sasha, 2026-12-06: «а чего обложку не вариант получить треков?… айтюнс же апишка…
сет-лист и другие с кем можно связать»; «и артистов понять сможем и отличить музыкальную группу,
а значит выводить как актёров красиво»). Concerts only (`MediaPresentationProfile.showsSetlist`).

Worker route: `GET /v1/music/concert?artist=&show=&year=&track=…&track=…` (piratic-watch
`workers/tmdb-proxy/src/music.js`), kept in KV a month (a day when a source failed), stale copies
served at once. App: `ConcertMusicClient` / `ConcertMusic` (PiraticMetadata `Music/`), loaded by
`MediaItemModel.loadConcertMusic` right after the details, with kino.pub's «Artist / Show»
(localized title = artist, original = show), the year and every set-list name in order ("" for an
unnamed one, so the answer lines up by index).

## Sources

| What | Source | Key | Notes |
|---|---|---|---|
| Song cover, album, year, Apple Music link | iTunes Search API | none | One `lookup?id=<artist>&entity=song&limit=200` per artist, matched locally (case, brackets, «- Remastered», `&`); at most 6 single searches for the rest. Studio album wins over live, compilations, singles. ~20 calls/min limit per IP. Cover: `…/600x600bb.jpg`. |
| Group or person, links, members (instruments, years) | MusicBrainz `/ws/2/artist` (+ `url-rels+artist-rels+event-rels`) | none, User-Agent | 1 call/s: the worker waits 1.1 s between its calls. Members = «member of band» relations (backward on the group), merged per person. |
| Photos, Russian names | Wikidata SPARQL by MusicBrainz id (P434) → P18, `rdfs:label@ru` | none | One query for the artist and all members. Commons `Special:FilePath/…?width=500`. |
| The event | the artist's MusicBrainz event relations | none | That year's event whose name shares a word (≥3 letters, not «live/festival/tour») with the show; its place and MB setlist text. |
| The show's setlist page | setlist.fm REST `search/setlists?artistMbid=&year=` | `SETLISTFM_API_KEY` (free, non-commercial; apply at setlist.fm › Settings › API) | The year's setlist sharing ≥3 songs with kino.pub's, or naming the show (venue/city/tour). Not asked without the key. |

Not used: Spotify Web API (needs a client id/secret; Apple Music covers suffice on Apple
devices; the artist's Spotify link comes from MusicBrainz). Fanart.tv music art (by MBID) is a
possible later source for band photos and logos.

## App

- Set list rows lead with the album cover (`SetlistRow`, `@ScaledMetric` side), «time · album»
  under the name, menu «Открыть в Apple Music». The cover slot is kept from the first frame while
  the worker is asked and dropped only when no song has a cover. tvOS: the cover in the number's
  place on the song cards.
- «Состав» (group) / «Исполнители» (person): the cast rail's round portraits (`ConcertPerformer`,
  `MediaItemPerformersSection`, tvOS `MediaItemTVSections.performers`): the artist, current
  members, then former ones with years; MusicBrainz instrument names in Russian from a table.
  Select opens the person page by name.
- «Перейти в» in the hero's «…»: setlist.fm (the show, else the artist), MusicBrainz (the event,
  then the artist), Apple Music, Spotify, the artist's site.
