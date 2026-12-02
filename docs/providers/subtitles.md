# Subtitle services: OpenSubtitles, SubDL, SubSource

**Status: not probed with a key.** Endpoints and fields below come from two working open-source
clients (Stremio-SubSense, StremioSubMaker, read 2026-12-01). The services' own doc pages could not
be opened from our networks. Without a key: OpenSubtitles and SubDL answer 403 from Sasha's Mac
(2026-12-01); **SubSource's API times out at the TLS handshake from that network** (looks like
SNI blocking), so it may not work from the Apple TV at home either.

**Integration kind:** the viewer's own key, from the device (Settings › Integrations). Nothing goes
through our worker. Used by `Packages/PiraticMetadata/Sources/PiraticMetadata/Subtitles/` and
`Piratic/Views/Player/ExternalSubtitleInjection.swift`.
**Ids accepted:** IMDb id (the series' id + season + episode for an episode). No kino.pub, TMDB or
Kinopoisk id. Season / episode are the official numbering (`PlaybackMediaContext.officialNumbering`).

## OpenSubtitles (REST v1)

- Base `https://api.opensubtitles.com/api/v1`. Every call: `Api-Key: <consumer key>` (from
  opensubtitles.com/consumers) and a named `User-Agent` (`Piratic v1.0`). No key → 403
  `{"message":"You cannot consume this service"}`.
- `POST /login {username, password}` → `{token, base_url, user}`; `Authorization: Bearer <token>`
  on `/download`. Token lasts ~24 h. VIP accounts get `base_url` `vip-api.opensubtitles.com`
  (not used yet).
- `GET /subtitles` — params sorted alphabetically, lower-case (else a redirect): `imdb_id`
  (number, no `tt`), or `parent_imdb_id` + `season_number` + `episode_number`; `languages`
  (`ru,en`, ISO 639-1); also `moviehash`, `hearing_impaired`, `order_by`.
  Response `data[].attributes`: `language`, `release`, `hearing_impaired`, `download_count`,
  `foreign_parts_only`, `machine_translated`, `ai_translated`, `files[].file_id`, `files[].file_name`,
  `feature_details.season_number` / `episode_number` / `imdb_id`, `moviehash_match`.
- `POST /download {file_id, sub_format}` → `{link, file_name, remaining, reset_time}`; the link is
  a plain GET, no headers. **Quota:** 5 downloads/day without an account, 20 with a free one, more
  for VIP; 406 when used up. Searching is not counted.

## SubDL

- `GET https://api.subdl.com/api/v1/subtitles?api_key=…` (key from subdl.com/panel/api). A bad key:
  403 `{"status":false,"error":"not_authorized"}`.
- Params: `imdb_id` (with `tt`), `tmdb_id`, `type` (`movie` / `tv`), `season_number`,
  `episode_number`, `languages` (upper-case two letters, comma-separated), `subs_per_page` (≤ 30),
  `page`, `releases`, `hi`, `full_season`.
- Response: `status`, `results[]` (title: `imdb_id`, `tmdb_id`, `type`, `name`, `sd_id`, `year`),
  `subtitles[]`: `release_name`, `name`, `lang`, `language` (code), `url` (`/subtitle/<id>.zip`),
  `hi`, `season`, `episode`, `episode_from`, `episode_end`, `full_season`, `releases[]`, `author`;
  `totalPages`. Numbers may come as strings or `""`. A season pack fills `episode` with its first.
- Files: zips at `https://dl.subdl.com` + `url`.

## SubSource

- Base `https://api.subsource.net/api/v1`, header `X-API-Key` (key from the account on
  subsource.net). 401 bad key, 429 rate limit (`X-RateLimit-Reset`).
- `GET /movies/search?searchType=imdb&imdb=tt…` → `{success, data:[{movieId, type, season}]}` —
  a series answers one row per season.
- `GET /subtitles?movieId=&language=russian&limit=100&page=` → `{success, data:[{subtitleId,
  language, releaseInfo (string or list), hearingImpaired, downloads}], pagination:{pages}}`.
  Languages are full lower-case English names.
- `GET /subtitles/{subtitleId}/download` → a zip (`Accept: application/zip`), sometimes a pack.
