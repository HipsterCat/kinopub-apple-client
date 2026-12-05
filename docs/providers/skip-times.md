# Skip times: SkipDB, TheIntroDB, IntroDB, AniSkip, Anime Skip

Probed from Sasha's Mac on 2026-11-29 (the cloud runner cannot reach any of these hosts).
Code: `Packages/PiraticMetadata/Sources/PiraticMetadata/SkipTimes/`. Order a kind is won in:
`MetadataService.skipTimesOrder`.

| Source | Read | Ids | Kinds | Runtime matching | Licence |
| --- | --- | --- | --- | --- | --- |
| SkipDB (skipdb.tv) | `GET api.skipdb.tv/api/segments?imdb_id&season&episode&duration=<s>`, keyless, 120/min | IMDb | intro, recap, outro, preview | yes (shifts to the cut) | ODbL 1.0 + reciprocity |
| TheIntroDB (theintrodb.org) | `GET api.theintrodb.org/v4/media?imdb_id&season&episode&duration_ms`, keyless, 5 000/day per IP | IMDb / TMDB / TVDB | intro, recap, credits, preview | yes | **proprietary**: no redistribution, no derived database, no server-side proxying for many users (terms 4.3, 6.1, 2026-09-20) |
| IntroDB (introdb.app) | `GET api.introdb.app/segments?imdb_id&season&episode` (films `&is_movie=true`), keyless | IMDb | intro, recap, outro, post_credits (a scene, not read) | no | ODbL; daily open-data export; no bulk crawling of the API |
| AniSkip (aniskip.com) | `GET api.aniskip.com/v2/skip-times/{mal}/{ep}?types=op&types=ed&types=recap&types=mixed-op&types=mixed-ed&episodeLength=0` (a real length a few dozen s off gets 404), keyless | MyAnimeList, per season entry | op → intro, ed → credits, recap | `episodeLength` per result; we drop cuts > 20 s off | open source |
| Anime Skip (anime-skip.com) | `POST api.anime-skip.com/graphql`, `X-Client-ID` (Info.plist `AnimeSkipClientID`, public) | AniList (`findShowsByExternalId(service: ANILIST)`) | timestamps mark section starts: Intro / New Intro / Mixed Intro, Recap, Credits / New Credits / Mixed Credits, Preview (+ Canon, Filler, Title Card…) | `baseDuration` per episode; we drop cuts > 30 s off | — |

Season N of an anime is found by walking N − 1 `SEQUEL` links (TV / TV_SHORT / ONA) on
AniList's public GraphQL (`graphql.anilist.co`, `Media(idMal:)`), `AnimeSeasonIDs`.
Anime Skip episodes often have `number: null` and only `absoluteNumber`; we match either.

## Matching notes

Moved from `docs/research/upcoming/skip-intro/data-sources.md` (2026-11-30), plus what other clients do.

- Episodes are asked by the **series** id + season/episode in TMDB/IMDb numbering, never kino.pub's
  block numbering; reuse the season match from the media model.
- A segment that runs «to the end» needs the runtime; drop it when the runtime is unknown.
- Every source is best-effort: offline, 404, 429 or a decode error means no markers, never an error.
- IntroDB returns `confidence` (0…1, agreement between submissions). Rivulet drops segments below
  0.5 (`RivuletCore/Playback/IntroDBClient.swift`) and gives fallback markers negative ids so they
  never collide with the server's own.
- TheIntroDB also takes submissions (TMDB id + the user's API key); reads need no account. Silo
  ships it as a marker plugin (`Silo-Server/silo-plugin-markers-theintrodb`, AGPL). Its terms
  rule out the worker proxy the 2026-10 research proposed; reads stay on the device.
- Coverage of Russian-only titles is expected to be thin; measure the hit rate on a sample of
  kino.pub ids before adding UI that depends on it.

## Handing data on to SkipDB

IntroDB's (ODbL → ODbL) and AniSkip's (its author allowed it, aniskip/aniskip-api#728,
2026-12-04). Never TheIntroDB's, Anime Skip's or AniLibria's. The app posts ids to the worker,
`POST /v1/skipdb/contribute?imdb=&s=&e=` (`workers/tmdb-proxy/src/skipdb.js`); the worker reads
IntroDB and SkipDB itself and posts what SkipDB lacks with `SKIPDB_API_KEY` (a worker secret),
without `duration_ms` because IntroDB does not say which cut it timed. ODbL asks that IntroDB is
credited in the database that takes its data: that is SkipDB's dataset, so its maintainers should
know (hello@skipdb.tv).

AniSkip: the app adds `&mal={season's MAL entry}&ms={our stream length}`; the worker reads the
episode from AniSkip (KV copy of `/v1/skip/anime`) and posts pure op → intro, recap, ed → outro for
kinds SkipDB lacks and IntroDB did not cover, only from the cut within 20 s of ours, with that
cut's length as `duration_ms`. The app also reads AniSkip through that worker route first.
