# AniDB

**Status: live through the worker** (`/v1/ratings/anime`, `src/anidb.js` in the private worker repo),
2026-11-30. The score appears only once the `ANIDB_CLIENT` secret is set.

## Id

AniDB publishes no id lookup by MAL / TMDB / IMDb. The worker reads
[Fribb/anime-lists](https://github.com/Fribb/anime-lists) `anime-list-mini.json` (one line, ~6 MB,
rebuilt daily; fields `anidb_id, mal_id, anilist_id, kitsu_id, tvdb_id, themoviedb_id, imdb_id,
anisearch_id, livechart_id, anime-planet_id, simkl_id, …`) through Cloudflare's cache, cuts out the
entry with our `mal_id` and keeps `anidb` + `kitsu` per MAL id for 30 days. Both ids go to D1
`title_key` (method `fribb`), so the Title IDs sheet shows them in «Аниме».
Wikidata P5646 also links AniDB (client `WikidataSource`, link chip only).

## Rating

Only the [HTTP API](https://wiki.anidb.net/HTTP_API_Definition) carries it
(`<ratings><permanent count=…>`; the temporary one stands in for a fresh show). Rules that get an
address banned if broken:

- a registered client: name and version from <https://anidb.net/software/add> (needs an AniDB account);
- at most one request every 2 s; the same anime at most once a day (cache it);
- `http://api.anidb.net:9001/httpapi?request=anime&client=…&clientver=…&protover=1&aid=…`, gzip body.

Worker: secrets `ANIDB_CLIENT` / `ANIDB_CLIENTVER` (default 1); port 9001 over a TCP socket
(`cloudflare:sockets`, Workers' fetch() only reaches standard ports); 3-day cache, one request per
2.5 s across the worker (KV `anidb:gate`), a `Banned` answer closes the gate for a day.
Not reachable from the cloud dev containers; the page `anidb.net/anime/{aid}` is not scraped
(AniDB bans scrapers).

## App

`ExternalRating.Kind.aniDB` (0…10, votes) → `MediaScoreLogo.Source.aniDB` (`ratings/anidb` mark),
next to MyAnimeList, AniList and Shikimori; page link `ExternalLink.Site.aniDB`.
