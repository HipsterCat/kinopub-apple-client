# Sources and id matching in other projects

Read 2026-11-30 from the local checkouts in `~/Documents/GitHub/` and the public Silo plugin repos.
Evidence, not law. Per-source facts went into [docs/providers/](../providers/README.md); this file keeps
the cross-cutting ideas: how other projects match one title across id spaces and merge what several
sources say. Planned work from it is in Asana, not here.

Our baseline: the worker's title entity (`src/titles.js` in `HipsterCat/piratic-watch`): `title`,
`title_key (source, value) → title_id`, `title_score`, `title_conflict`; a clash is never merged,
a `manual` key always wins.

## Silo server (`silo-server/internal/metadata`, Go)

The most complete matcher of all the repos read.

- **Provider chain per library and per level** (`chain.go`): movie / series / season / episode each
  have their own ordered list of providers. TVDB wins episodes, TMDB wins movies by default
  (plugin manifests carry `default_priority` per level).
- **Fill-empty merge with locks** (`merge.go`): later providers only fill empty fields; locked
  fields are never touched; provider ids are unioned, never overwritten. Language fields (title,
  overview) merge separately from language-free ones (year, runtime, ids).
- **Candidate grouping** (`match_candidates.go`): search results from all providers are collapsed
  by their tmdb/tvdb/imdb fingerprint; a candidate records which providers returned it
  (`sources`, `agreement_hints`). Score: trusted id equal to a hint +100 each, every corroborating
  provider +12, exact title +45 (else similarity × 35, over the original title and every alias),
  exact year +20 (±1 → +5), richness of ids. The score keeps its **reasons** (`exact_title`,
  `trusted_imdb_id`, `quarantined_tvdb_id`…), which is what a person sees in a manual-match sheet.
- **Id consensus / quarantine**: when two canonical ids agree that two results are the same work and
  a third id disagrees, the odd id is quarantined for the rest of the pipeline, so a later detail
  response cannot bring it back.
- **Episode-title validation, positive only** (`episode_match_validation.go`): an ambiguous
  exact-title series match is settled by comparing a few local episode titles with each
  candidate's; missing or generic data leaves the item unmatched rather than rejecting.
- **Deterministic content id** (`contentid/contentid.go`): `movie-tmdb-603`, `series-tvdb-81189`,
  `episode-tvdb-81189-1-5`, `local-<hex>` until matched; the episode id embeds the series anchor.
  Precedence is frozen by a scheme version. Two servers holding the same title share state.
- **Integrity repair** (`provider_id_integrity.go`, `anchored_identity_repair.go`): duplicates that
  share a provider id are merged onto one canonical row, except when both hold real user content
  (a director's cut and a theatrical cut can share an id); a wrong-version merge is undone only
  with complete evidence, anything less stays manual.

## Silo plugins (GitHub, `Silo-Server/silo-plugin-*`)

Capability families from the SDK: `metadata_provider.v1`, `marker_provider.v1`, `image_resolver.v1`,
`watch_sync_provider.v1`, `scan_source.v1`, `scheduled_task.v1`, `event_consumer.v1`, `auth_provider.v1`,
`http_routes.v1`, `request_router.v1` and more. Worth copying:

- **Enrichment providers never search** (MDBList): they need an IMDb or TMDB id from a primary
  provider, else return nothing. Lookups arriving within 250 ms are batched into one request (≤100
  ids); 3 req/s; on quota they pause until `X-RateLimit-Reset`; not-found, quota and outage are
  different status codes.
- **Watch-sync contract**: `ApplyEvents` is at-least-once with a stable `event_id`, so applying must
  be convergent; `ListRemoteState` pages watched / progress / favorite / watchlist with a cursor and
  a `complete_snapshot` flag; a missing remote record never clears local state. Simkl reads
  `/sync/activities` first and pulls only lists whose timestamp moved; PIN device sign-in
  (simkl.com/pin), AUTH V1 to be retired about April 2027.
- **Floppy** is a self-hosted tracker (`dannyvfilms/Floppy`) with a ListenBrainz-style token; only
  TMDB titles sync.
- TVDB plugin uses a shared caching **metadata proxy** (`metadata.siloserver.org`) for all installs,
  the same idea as our worker.

## AniShelf (`MyAnimeList/Sources/Network/TVMazeResolver.swift`)

TVmaze resolution ladder for a TMDB series: stored confirmed mapping → TVmaze lookup by TVDB id →
by IMDb id → **only on user request** a title search whose pick is saved after the user confirms it.
Automatic resolution never searches by title. Seasons map to their parent series.
`docs-ai/006-broadcast-and-reminders/broadcast-availability-policy.md` is a clean table for when
TMDB and TVmaze disagree on the next air date (show TVmaze, mark «possibly wrong»; TMDB only date
shows as «Expected»; numbering disagreements are ignored). Also: Infuse deep links by TMDB id
(`infuse://series/{id}-{season}-{episode}`) in an «Open in…» menu.

## Plozz (`Sources/MetadataKit`, `PublicMetaDBService`, `CoreModels/AnimeIDBridge.swift`)

- `docs/METADATA_ARCHITECTURE.md`: keyless per-IP sources (AniList, Kitsu, TVmaze, Deezer,
  MusicBrainz) called from the device scale without a shared quota; TMDB only through one
  edge-cached proxy key; image bytes always straight from the CDN. Disk cache of resolved URLs per
  (type, kind, stable id) with **positive TTL 30 days, negative TTL 3 days**.
- `AnimeIDMapping`: anime ids (AniDB / AniList / MAL) and server ids (TMDB / TVDB / IMDb) are
  disjoint; a bridge comes only from a source that knows both, never from titles.
- **PublicMetaDB** (`publicmetadb.com/api/external`): a community database with id mappings
  (`/mappings`, `/mappings/lookup`), anime season chunks (TMDB season → anime entries,
  `/anime-seasons`), watched / resume / dropped tracking, ratings, lists. Per-page ETags make a
  repeat history read cost 0 body bytes. Account key paired by QR.
- `ProviderKinoPubDemo`: Plozz renders a bundled kino.pub catalogue (140 titles) for UI checks with
  Russian titles.

## Others

- **Rivulet**: IntroDB as an opt-in fallback for markers (sends ids to a third party); show TMDB id
  resolved tmdb → tvdb → imdb through the proxy's `/tmdb/find`, with nil cached too.
- **CrossWatch** (`cw_platform/id_map.py`, `anime_mapping/`): id key priority
  tmdb > imdb > tvdb > trakt > mal > anilist > kitsu > anidb > simkl; anime episode spans translated
  between numberings, absolute numbers as `#abs:`; per-pair user overrides of a mapping.
- **shinkrodb**: builds MAL ↔ AniDB ↔ TVDB ↔ TMDB files. TMDB search accepted only for a unique title
  with a complete release date; community mappings survive automatic ones; conflicting mappings for
  one id stop the run instead of picking one; an id is «gone» only after two explicit 404s; output
  replaced only after a complete write.
