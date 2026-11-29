# SakhTV (sakh.tv)

Second playback provider candidate (Sasha, 2026-11-29). Probed live 2026-11-29 with curl from
Sasha's Mac (the cloud container's network does not reach sakh.tv) on a **non-PRO** account, so
every stream answered with the same SakhTV promo clip: formats are known, real files are not.
Captures and the full endpoint list from the site's JS stayed on the Mac in `/tmp/sakhtv/`
(not in the repo: they carry the account's e-mail). Never commit a token or password.

**Verdict:** not a kino.pub clone. Paths look alike (`/api/v1/catalog`, `/api/v2/users/continue`),
the schema does not. It needs its own adapter; the kino.pub models and client do not fit.

## Host and headers

- Base `https://sakh.tv/api/`. The API answered from a Dubai VPN exit; the CDN did not (below).
- Auth is the header `Authorization: <token>` only. The `authToken` cookie alone gives
  `authorized:false`. `X-FORCE-CODE` and `X-MIRROR-HOST` changed nothing in tests.
- No total counts anywhere: `page=0..N` with `amount=K`, stop on a short page. `amount=1000` accepted.

## Sign-in

| Flow | Calls | Notes |
| --- | --- | --- |
| **Device code (fits tvOS)** | `GET v1/users/get_token` (no auth) → guest `{token, code:""}`; with it `GET v1/users/get_device_code` → 5 chars (`X22SD`); viewer opens `https://sakh.tv/user/devices?code=X22SD` (QR) and the site posts `v1/users/link_token {code}`; TV polls `GET v1/users/get` every 3 s until `id != 0` | No captcha. Steps 1–2 verified, linking not done |
| Password | `POST v2/users/login {login, password, captchaToken}` | reCAPTCHA required: not for the app |
| Other | `v1/users/logout`, `get_devices`, `device_logout {id}` | No refresh token seen; the token looks long-lived |

A guest token is enough for catalog and detail; `get_episodes` and `get_files` answer 401 without a user.

## Endpoints

| Area | Endpoint |
| --- | --- |
| User | `GET v1/users/get`, `v2/users/settings`, `v2/users/continue`, `v2/users/history/items?amount&page` |
| Serial catalog | `GET v1/catalog/serials_items?page&amount&sd&sf&genres&networks&voices&country&kp&imdb&agelimits&year_from&year_to&status` |
| Serial lists | `GET v1/catalog/items?category=all\|popular\|new\|favorites&kind&page&amount` (`kind=watching` …) |
| Movie catalog | `GET v2/catalog/movies/items?category=all\|favorites\|recommendations&kind&ref_movie_id&…` |
| Filter values | `v1/catalog/serials_params`, `v2/catalog/movies/params` |
| Search | `GET v2/common/search?query&amount&include_movies&include_serials&include_persons&include_collections` → `{serials, movies, persons, collections}`. RU and EN titles; not ids. `phrase=` on the catalogs does nothing |
| Other lists | `v2/collections?collections_amount&items_amount&page` (has `pages_total`), `v1/serials/get_updates?day=0..6`, `v2/serials/voices`, `v2/person/{id}` |
| Serial detail | `GET v1/serials/get?tvshow={slug}` or `?id=` → `seasons[{id, index}]` |
| Episodes | `GET v1/serials/get_episodes?season_id` → `[{id, index, name, preview, duration, is_viewed, rgs[]}]` |
| Serial playlist | `GET v1/serial/watch/media_episodes?tvshow&s&e&rg`, `v1/serial/watch/get_media?id={media_id}` |
| Serial stream | `GET v1/serial/watch/get_files?media_id` |
| Serial progress | `GET v1/serial/watch/get_pos?media_id` → `{episode_id: sec}`; `POST v2/serials/media/{media_id}/pos/{sec}`; `GET v1/serial/watch/set_pos?episode_id&t=0\|1` (watched toggle); `v1/seasons/set_viewed`, `v1/serials/set_viewed` |
| Movie detail + stream | `GET v2/movie/{id_alpha}` or `v2/movie/{numeric id}`: streams are inside the detail |
| Movie progress | `GET v2/movie/{alpha}/pos`, `POST v2/movie/{alpha}/pos/{sec}` |
| Favourites | `POST\|PUT\|DELETE v2/movie/{alpha}/fav {kind}`; `POST\|DELETE v2/serial/{slug}/fav {kind:"watching", notify, voices[]}`; `…/like` |
| PRO only | `v1/seasons/dl_list` → 403 "user is not premium" |

## Catalog and ids

- Full crawl 2026-11-29: **7 624 serials** (8 pages of 1000) and **12 999 movies** (13 pages).
  `available` was false on every item for this non-PRO account.
- Slugs: serials `tvshow` (`dexter`), movies `id_alpha` (`10_truths_about_love-2023`); movies also by numeric id.
- Names: serials `name` / `ename`; movies `ru_title` / `origin_title`.
- 🔎 **List and search items carry `kp_id`, `imdb_id`, `tmdb_id`, and they are wrong** (decoys, maybe
  anti-scraping, maybe non-PRO only). Dexter in the list: kp 8101597, tt16810703; in detail kp 277537,
  tt773262 (real, = tt0773262). Superman IV: list kp 4641230 / tt27244729, detail kp 1926 / tt0094074.
- **Detail has the real ids**: movies `kp_id`, `imdb_id`; serials `kp_id`, `imdb_url` with leading zeros
  dropped (pad the number to 7 digits). No tmdb in either.
- `kp=` / `imdb=` catalog filters are **minimum ratings** (0–9.999), not id lookups. There is no lookup by id:
  matching to our titles means fetching every detail once (~20.6k calls) and keeping the ids.
- Images on `stvcdn.org` in sizes 0.1x–3x with a trailing dot; the web appends the extension (`…1x.` + `webp`).
  Also covers, logos (language variants), backdrops, with colour metadata.

## Ratings and numbers (detail only)

Stored in D1 `sakhtv_title` at crawl time (`scores_at`) and refreshed live when a title is opened, cached like the other
sources' ratings (Sasha, 2026-11-29: «пусть оценки хранятся на будущее но обновлять сможем и в моменте»).

- Serial `v1/serials/get`: `kp_rating`, `imdb_rating`, `views`, `fav_amount`, `likes {likes, dislikes, score}`,
  `like` (viewer's own vote), `user_rating`, `agelimits`, `runtime` (string, minutes per episode), `year`,
  `year_end` (0 while airing), `status` ("Завершен"…).
- Movie `v2/movie/{id}`: `kp_rating`, `imdb_rating`, `views`, `popularity`, `favorites`, `likes {…}`, `like`,
  `agelimits`, `runtime` (int minutes), `release_date`, `status` ("выпущен"…), `budget`, `revenue`, `dolby`.
- No kp/imdb vote counts. Lists carry ratings too, but list data is not trusted (decoy ids).

## Streams (format only: non-PRO got a promo stub)

- **Serials**: `get_files` → `files[]` progressive MP4 (360p, SD 480, HD 720, FullHD 1080; `{src, type, w, h, ql}`),
  `tracks[]` subtitles, `playlist` HLS `master.m3u8`, `playlist_variants[hls, hls2, hls3]` (web player is jwplayer +
  hls.js and forces `hls3` on Safari). **Voiceovers are separate media**: each episode's `rgs[]` is one entry per voice
  (`{id = media_id, rg, runame, tracks[]}`), so switching voice loads another stream, not an audio track.
- **Movies**: `sources = {default: HLS master, pd: {files[], tracks[]}, variants[]}`, one stream with
  `audio_tracks[{id, title, iso_639_1}]`, `subtitles[]`, `dolby {channels: 6, label: "5.1"}`.
- URLs are signed (`uid, sid, st, sig`), expire in ~7 days (HLS) / ~8 days (MP4), and carry `i=<requesting /24>`:
  **a stream URL is likely valid only from the IP that asked for it**, so the device must request it itself,
  never the worker. No cookies needed.
- CDN `ext-edge*-spb*.stvcdn.org`: TCP 443 connects, TLS is reset from the Dubai VPN exit. Needs a RU exit or a
  test from the device on a RU network. Unverified: subtitle file format (VTT vs in-HLS), playback without auth.
- Position saves return `client_fingerprint`; when it changes (network change) the web player reloads.

## Example shapes (trimmed)

```json
// v1/serials/get_episodes
{"id":2052,"index":"1","name":"Декстер","duration":3183.18,"is_viewed":0,
 "rgs":[{"id":262452,"rg":"foxcrime","runame":"FOX Crime","url":"/watch/media/262452",
   "tracks":[{"id":101699,"label":"eng [eng]","lang":"eng","kind":"subtitles"}]}]}

// v2/movie/{alpha}
{"id":10397,"id_alpha":"10_truths_about_love-2023","imdb_id":"tt15483404","kp_id":4747474,"runtime":85,
 "audio_tracks":[{"id":123576,"title":"Dub","iso_639_1":"rus"},{"id":123577,"title":"английский","iso_639_1":"eng"}],
 "subtitles":[{"id":104670,"title":"[rus] Forced","iso_639_1":"rus"}],
 "sources":{"default":"…master.m3u8?…","pd":{"files":[…],"tracks":[…]},"variants":[…]},
 "user":{"is_fav":false,"fav_kind":"","position":0}}
```

## Versus kino.pub

| | kino.pub | SakhTV |
| --- | --- | --- |
| Items | one `items[]` with `type` | serials (v1) and movies (v2) apart |
| Title | `"RU / EN"` in one field | `name`/`ename`, `ru_title`/`origin_title` |
| Ids | numeric `id`, `kinopoisk`, `imdb` ints | slug (`tvshow`, `id_alpha`); real kp/imdb only in detail |
| Episodes | `seasons[].episodes[].files[]` in detail | per season, own call |
| Dubs | audio tracks in one HLS | serials: one stream per voice; movies: audio tracks |
| Paging | `pagination{total, current, perpage}` | short page = end |
| Auth | OAuth2 device flow, bearer + refresh | device code, one long-lived token |

## Plan

Planned in Asana (Kinopub Engineering project plan), not here.
