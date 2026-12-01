# Provider catalogue

One page per external source. **A provider is not integrated before its sheet exists.**

The sheet is written from the provider's documentation *and* from real captured responses — the docs
lie about optional fields everywhere. The point is to know everything a provider *can* give before
deciding what we take, so we never again call one endpoint out of eight (defect 4 in
[metadata-architecture](../../.claude/skills/metadata-service/SKILL.md)).

Rules of the road: [policies/metadata-architecture](../../.claude/skills/metadata-service/SKILL.md).
Integration order and hosting: [plans/2026-08-11-metadata-service](../archive/plans/2026-08-11-metadata-service.md).

## Why the sheets are the first stage

A single provider is dozens of models. IMDb's surface, as an illustration of the shape a mature
sheet has to cover — every line is at least one table:

> Title · Report · FullCast · Posters · Images · Trailer · Ratings · UserRatings · SeasonEpisodes ·
> ExternalSites · Wikipedia · Reviews · MetacriticReviews · FAQ · Awards · Top250Movies ·
> Top250TVs · MostPopularMovies · MostPopularTVs · InTheaters · ComingSoon · BoxOffice ·
> BoxOfficeAllTime · Name · NameAwards · Company · Keyword · YouTubeTrailer

Multiply by ten providers. The sheet is what keeps that from being discovered one missing field at a
time, in app code, at runtime.

## Status

| Provider | Sheet | Integrated | Notes |
| --- | --- | --- | --- |
| kino.pub | [kinopub/](kinopub/) | base source | Library, streaming, dubs, quality, account. Authoritative for those, only those. The vendor's own docs, verbatim, one file per area — our verified findings are marked 🔎 inside them |
| TMDB | **[tmdb.md](tmdb.md)** | partial (worker proxy) | Sheet written and probed live. Field inventory shows we map ~18 of 33 movie fields and 6 of 20 append slots; zero appends at season/episode/person level; `discover`, `trending`, `changes`, `search` never touched |
| Kinopoisk proxy (`kpapp.link`) | **[kinopoisk-proxy.md](kinopoisk-proxy.md)** | **yes — offline pipeline + live worker** | Four endpoints, no auth, Kinopoisk id only: facts, reviews, staff, images. `fetch_kinopoisk_proxy.py` (lazy, per-title) wires all four into the record; the worker's live `/v1/title` currently wires `facts` only, with `staff`-based photos/reviews/images as the natural next step. Gaps named in the sheet — reviews are page 1 of N, `BLOOPER` facts and all non-actor crew are dropped |
| Kinopoisk Unofficial | partial, `tools/kinopoisk-metadata/` | partial (user key) | **OpenAPI: `https://kinopoiskapiunofficial.tech/documentation/api/openapi.json`** — the full surface, generate the sheet from it. **500 requests/day**, so a full pass ≈ a month; import the existing pull, do not repeat it. Offline pipeline already models far more than the app calls |
| SakhTV | **[sakhtv.md](sakhtv.md)** | no (probed 2026-11-29) | Second playback provider candidate. Own schema (not a kino.pub clone), device-code sign-in without captcha, 7.6k serials + 13k movies; real kp/imdb ids only in detail (list ids are decoys); stream URLs signed per requesting IP |
| soap4.me | **[soap4me.md](soap4me.md)** | worker (2026-11-29) | Series service. Whole catalogue in one anonymous call with real imdb/kp/tvdb/tvmaze ids; ratings, show reviews, per-episode ratings anonymous; films, streams, comments need a token |
| tvoe | **[tvoe.md](tvoe.md)** | worker (D1 catalogue + match, 2026-11-29) | ~4.7k titles, best Russian posters/logos/textless covers; no imdb/kp ids, matched by name + year + kind + runtime; RU addresses only |
| Apple (uts-api) | — | no | The Apple TV catalogue API Subler uses; storefronts, shelves, images, ratings, cast, seasons. Keyless, broad, best single "where to watch" source |
| iTunes Search | — | no | Keyless, trivial, good artwork and descriptions; store coverage only |
| IMDb (public datasets) | — | no | Only free source of **per-episode** IMDb ratings. Batch dump, not an API |
| TheTVDB | — | no | Episode-level authority where TMDB is thin; Subler has a working client |
| Characters (MAL/Jikan, Shikimori, TheTVDB) | **[characters.md](characters.md)** | worker `/v1/characters` (2026-11-29) | An animated title's characters with art and who voices them; not measured live yet |
| OMDb | **[omdb.md](omdb.md)** | 🔎 probed, fetcher live | 150 real responses captured. **RT + Metacritic, and only for movies** — 136/138 movies had RT, 1/11 series did. Geography turned out irrelevant (France, Japan, Hong Kong, Jordan all covered). IMDb id only, so it never resolves identity. **1 000/day** = 53 days for one pass, so it is lazy by construction with no sweep mode. Errors arrive as HTTP 200 with `Response:"False"` |
| OpenSubtitles, SubDL, SubSource | **[subtitles.md](subtitles.md)** | from working clients, no key probe | Subtitles for a language kino.pub lacks, with the viewer's own key. IMDb id + official season/episode. OpenSubtitles counts downloads (5/day, 20 with an account); SubDL and SubSource hand out zips. SubSource's API times out from Sasha's network |
| Skip times (SkipDB, TheIntroDB, IntroDB, AniSkip, Anime Skip) | **[skip-times.md](skip-times.md)** | yes (client; SkipDB contribution via worker) | Licences differ: TheIntroDB may not be passed on |
| Trakt | — | no | Watched state, progress, recommendations. Needs user OAuth |
| Simkl / MDBList | — | no (MDBList: critics via worker) | Simkl: watch sync, PIN device sign-in, `/sync/activities` first. MDBList: enrichment by IMDb/TMDB id only, ≤100 ids per call. Facts from Silo's plugins: [research/other-projects-sources.md](../research/other-projects-sources.md) |
| MyAnimeList | **[myanimelist.md](myanimelist.md)** | **yes — public ratings** | Official v2 `X-MAL-CLIENT-ID`; mean + `num_scoring_users` (18h cache). OAuth redirect `piratic://myanimelist` prepared |
| Shikimori | **[shikimori.md](shikimori.md)** | OAuth prepared | Piratic User-Agent; GraphQL preferred for reads; `user_rates` scope; redirect `piratic://shikimori` |
| AniList | — | no | Anime, alongside MAL / Shikimori |
| Plex / Jellyfin | — | no | User-linked libraries, not metadata sources |
| **IntroDB** | see [skip-times.md](skip-times.md) | yes (client) | One of the skip-time sources |
| **TVmaze** | — | worker `/v1/tvmaze`, artwork in `sources.js` | Keyless, episode-level: air dates, schedules, per-episode artwork. Lookup by TVDB or IMDb id; AniShelf's resolution ladder in [research/other-projects-sources.md](../research/other-projects-sources.md) |
| **Wikidata / Wikipedia** | — | no | The id bridge between everything, plus person bios. We already capture `wikidata_id` from TMDB and do nothing with it. `WikidataArtworkProvider.swift`, `WikipediaArtworkProvider.swift` |
| **Kitsu** | — | no | Anime, alongside AniList/MAL. `KitsuArtworkProvider.swift` |
| **OpenSubtitles** | — | no | Subtitles. `Lume/Services/Network/OpenSubtitlesClient.swift` |
| Overseerr / Jellyseerr | — | no | Request management, not a metadata source. `Plozz/Sources/SeerService/` |
| PublicMetaDB (publicmetadb.com) | — | no | Community id mappings (incl. TMDB season → anime entries), watched/resume tracking, ratings, lists; per-user key. Client: `Plozz/Sources/PublicMetaDBService` |
| Floppy | — | no | Self-hosted tracker; Silo syncs it by TMDB id only |
| Must | [must.md](must.md) | worker `/v1/must` | Must score + rates, IMDb/RT relayed, viewers' reviews (often Russian), streamings for the caller's country. Unofficial site API, matched by name |

"no" means candidate, not commitment. Order is set by stage 5+ of the plan.

## What the reference projects already solved

Working clients exist for most of the table above, in three local repos. Lift models and request
shapes from them rather than re-deriving from vendor docs — but read the policy first: **a client
that belongs server-side does not get copied into the app** because it exists in Swift somewhere
else.

| Repo | Providers with working clients |
| --- | --- |
| `Plozz/Sources/` | TMDB, TheTVDB (v4), TVmaze, AniList, Kitsu, MAL, Simkl, Wikidata, Wikipedia, OMDb, Trakt, YouTube trailers |
| `Lume/Services/Network/` | TMDB, Trakt, MDBList, IntroDB, OpenSubtitles |
| `CrossWatch/providers/` | Trakt, Simkl, MDBList, Plex, Jellyfin, Emby, AniList |

**The part worth copying is not the clients — it is `Plozz/Sources/MetadataKit`'s runtime.** It has,
as separate files, exactly the registry properties our policy demands and our pipeline still lacks:

- `RateLimiter` + `ProviderCircuitBreaker` — per-provider isolation, so a dead source degrades only
  its own fields ("providers cannot block each other").
- `ResilientEnrichmentProvider` — fallback chains between providers for one field.
- `ArtworkRouter` / `OverviewRouter` — per-field precedence, routed by content type. This is our
  "declared precedence" table as code.
- `KeylessIDResolver` — identity resolution that needs no key, which is the cheap half of our
  identity ladder.
- `ProviderResultCache` + `MetadataCacheBudgetPolicy` + `MetadataDiskCache` — a cache with a budget,
  rather than an unbounded directory.
- `RelatedTitleMatcher` / `RelatedTitlesResolver` — similarity without a recommendations API.

## Sheet template

```markdown
# <Provider>

**Auth:** key / OAuth / none. Whose key — ours (server-side) or the user's.
**Quota:** documented limit, observed limit, what happens on exhaustion.
**Coverage:** where strong, where empty. Be specific: regions, eras, media types, and the
vote-count floor below which its data is noise.
**Ids accepted:** which of imdb / tmdb / kinopoisk / tvdb / its own it can be queried by.
**Integration kind:** system (our credentials, invisible) or user (their credentials, their quota).
**Import capabilities:** what can be bulk-imported vs only fetched per title — dumps, list exports,
OAuth-scoped user data.
**Images:** are the origin URLs stable, or do they carry a release/hash segment that breaks
re-crawls? This decides link-vs-snapshot.

## Endpoints

| Endpoint | Returns | We take | We skip, and why |
| --- | --- | --- | --- |

## Models

Field by field, with observed types and nullability — not documented ones. Note fields that are
documented but always empty, and fields that exist but are undocumented.

## Quirks

Encoding, HTML in text fields, placeholder image URLs, silent truncation, pagination lies, what a
`language`/`country`/storefront parameter actually changes.

## Verdict

Which fields of our merged document this provider should win, and under what conditions.
```

## Capturing responses

`tools/kinopoisk-metadata/probe.py` is the model: fetch raw JSON per endpoint into a local SQLite
cache untouched, then derive typed tables from that cache. Re-deriving then costs no quota, which
matters when a full pass takes a month, and it makes the sheet verifiable a year later.

## Reference implementations

Read before designing the equivalent piece. All are checked out under `~/Documents/GitHub/`.

| Project | Steal |
| --- | --- |
| [Subler](https://github.com/SublerApp/Subler) | `Classes/MetadataImporters/` — Apple `uts-api`, iTunes Store, TheTVDB, TMDB clients, and a clean `MetadataResult` map. The reference for "one Apple call answers almost everything" |
| [CrossWatch](https://github.com/cenodude/CrossWatch) | Provider matrix and sync semantics across Plex/Jellyfin/Emby/Trakt/Simkl/AniList/MDBList: watchlists, ratings, history, progress, rewatches, scrobbling |
| agregarr (`agregarr-develop/`) | **Working clients and models for ~6 services beyond TMDB** (MDBList, Trakt, MyAnimeList, Tautulli, Maintainerr, Overseerr…) — lift them and extend rather than re-deriving from vendor docs. Its 16k-line OpenAPI is also the best reference for a mature aggregator's surface: combined ratings, collections, discovery hubs, poster/overlay templates, job scheduling. It keys everything by `tmdbId`; we deliberately do not |
| [shinkro](https://github.com/shinkro/shinkro) + [shinkrodb](https://github.com/shinkro/shinkrodb) + [community-mapping](https://github.com/shinkro/community-mapping) | Community-curated cross-source id mapping — exactly our hardest problem, solved as data rather than as heuristics |
| [anibridge](https://github.com/anibridge) | Anime id mapping used as a service by other tools |
| [Film-Glance](https://github.com/FilmGlance/Film-Glance) | Nine rating platforms (RT critics+audience, Metacritic critics+user, IMDb, Letterboxd, TMDB, Trakt, Simkl) normalized to one scale, plus awards and tops. **Its README's integration post-mortem — which APIs were easy, which are flaky — is the cheapest evidence available for picking rating sources.** Read it before choosing. Stack (verified 2026-08-11): Supabase as primary DB, VPS for crawler/importers, Vercel for the app, Cloudflare DNS; RapidAPI as the multi-rating aggregator; video reviews fall back Piped → Invidious with 3 instances each and 8s timeouts; 30-day normalized cache + SWR + a daily cron refreshing the 25 most-popular expired entries |
| Silo (`silo-server/internal/metadata`, `Silo-Server/silo-plugin-*`) | The most complete title matcher read so far: per-level provider chains, fill-empty merge with locks, candidates grouped by id fingerprint with scored reasons, id quarantine, episode-title validation, deterministic content ids. Summary: [research/other-projects-sources.md](../research/other-projects-sources.md) |
| AniShelf (`MyAnimeList/Sources/Network/TVMazeResolver.swift`) | TVmaze resolution by stored mapping → TVDB → IMDb, title search only with the user's confirmation; TMDB/TVmaze air-date disagreement policy |
| Plozz (`~/Documents/GitHub/Plozz`) | Module-per-concern Swift Package layout with a `MediaProvider` abstraction and one service module per external service. Right instinct, mirrored problem — see the plan's structure section for what applies to us and what does not |
