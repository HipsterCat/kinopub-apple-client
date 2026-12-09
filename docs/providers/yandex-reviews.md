# Yandex reviews (film card in Yandex search)

The «Отзывы · N» block on the film/series card in Yandex search. Yandex's own UGC: authors
carry Yandex levels («Кинокритик 30 уровня»), not Kinopoisk accounts, so this is **not** a copy
of Kinopoisk reviews. Volume is large: Дюна (2021) on 2026-11-29 had 13 270 reviews and
225 125 star ratings (avg 4.1 / 5); Elsbeth 46 reviews, 2 850 ratings.

Measured in Sasha's browser on 2026-11-29. Worker route: `GET /v1/ratings/yandex`
(`workers/tmdb-proxy/src/yandex.js`).

## Endpoint

```
GET https://yandex.ru/ugcpub/digest
    ?objectId=ruw7709371          Yandex object id (ontoid), see below
    &otype=Film/Film              required; any Film/… works, missing = empty answer
    &appId=serp-desktop-ontodb
    &offset=0&limit=10            pager.realCount caps paging at 1000
    &ranking=                     "" = Yandex order, by_time = newest first
    &add_rating_stats=1&use_export_rating_stats=0
    &notEscapeUserDisplayName=1
```

No cookie, key, csrf or `sk` needed (fetched with `credentials: "omit"`). The search page
itself also calls `/search/ugc2/desktop-digest` (HTML, needs `sk`) — not used.

Answer (fields seen):

- `view.views[]`: `{type:"/ugc/rating"}`, then `/ugc/review` items, then a `/ugc/button`.
  Review: `id`, `time` (ms), `author {name, pic, signPrivacy, pkPath, professionLevel,
  professionLevelNum, publicId, reviewsCount, verified}`, `text`, `rating {val, max:5}`,
  `rating10 {val, max:10}`, `object {id, type}`, `meta {moderated, blocked, publicRating}`,
  `reactions {likesCount, dislikesCount, trustedLikesCount, myReaction, myTrustedLike}`,
  `textLanguage`, `textLanguageName`, `textTranslations[] {textLanguage, text, textLanguageName}`.
  Avatar: `https://avatars.mds.yandex.net/get-yapic/{pic}/islands-68`.
- `ratingStats {one, two, three, four, five, total, avgRating}` — the star rating.
- `pager {rating, totalCount, realCount, rating10, reviewCount, feedbackCount}`.
- `reviewsSummary`, `csrfToken`, `zeroSuggestForSearch` (unused).

## Object ids

For a title with a Wikipedia article the ontoid is the article's **page id** with the wiki
prefix: `ruw7709371` = ru.wikipedia pageid 7709371 (Дюна, 2021, Q60834962); `enw75366143` =
en.wikipedia pageid (Elsbeth, no ru article). Guesses like `kp5364708`, `Q…` return empty.
Titles without any article are keyed by their **Kinopoisk id**: `kin` + the id padded to 9
digits (2026-12-06: Ледяная стена, 2026, KP 13837656 → `kin013837656`, 386 votes, read from the
`objectId` in a yandex.ru/search page). A title that has an article answers nothing under `kin…`
(`kin000409424` for Дюна is empty), so `kin…` is tried last.

Path in the worker: Wikidata item (hint, `haswbstatement:P2603=kp`, `P345=imdb`; neither →
`wbsearchentities` by original then Russian name, the item with the same name, release year ±1
and film/series class, src/match.js) → `ruwiki` / `enwiki` sitelinks → `action=query&titles=`
page ids → try `ruw…`, then `enw…`, then `kin{kp:09}` (kp from D1 by imdb when not given).
Yandex search suggest (`suggest-ya.cgi`) has no entity ids; the search page has them but is
behind a captcha for servers.

## Reachability

- Sasha's browser (Mac, Dubai): 200.
- Cloud container and the Mac `device_bash` VM: blocked (no connection).
- Cloudflare worker: 200 (2026-11-29: Knives Out kp 1188529 → ruw7940699, 4.4/5, 377 873 votes, 27 418 reviews). Elsbeth by kp only: 404 (Wikidata has no P2603 for it), the app also sends imdb.
- GitHub search (2026-11-29): no public code scrapes the film digest; `ugcpub` hits are all
  Yandex Maps business reviews (`/maps/api/business/fetchReviews`), a different API.

## Outbound link (2026-12-09)

Reviews have no page of their own, so the «Яндекс» score opens the search card. A bare
`{title} отзывы` picks Yandex's most popular work of that name: «Раскопки отзывы» opened the 2021
film for the 2026 series, while the worker had read the series' own card (`kin013796692`,
8 votes, 2 reviews). The app now searches `{title} сериал|фильм {year} отзывы`, which opens the
right card. Yandex's entity link (`ento=0o…`) is a protobuf with a checksum we cannot make, and
hand-made ones trip the captcha. Each review's `rating10` is the author's own score on 10 (the
card shows it); `rating.val` is it rounded to 5 stars (3/10 and 4/10 are both 2 stars).
An audit of all 101 stored matches on 2026-12-09 found none of another work; Yandex's
`object.type` (`Film/Series@on` vs `Film`) is not a safe kind check: miniseries read `Film`.
