# Characters and their voices

What the title page's «Персонажи» row is made from (Sasha, 2026-11-29, after TheTVDB's anime
pages: «у мультиков (аниме) чарактерс … и их голоса снизу показывает кто озвучивал»). Animation
only (`MediaPresentationProfile.showsCharacters`). Worker route: `GET /v1/characters`
(`workers/tmdb-proxy/src/characters.js`), cached in D1 `character_cache` (14 days, a miss 3).
App: `CharactersClient` / `TitleCharacter` (PiraticMetadata `Characters/`), loaded by
`MediaItemModel.loadCharacters` after the page's metadata. Settings › Details › Characters
switches it off.

**Not measured live yet**: the cloud thread that wrote this could not reach Jikan, Shikimori or
TheTVDB (egress allowlist). Shapes below are from the providers' documentation; check the
first live answer and correct this sheet.

## Where TheTVDB's characters come from

TheTVDB keeps its own, community-edited character records: every series / movie has
`characters[]`, each a character with its own art, linked to a person record. There is no
"voice" flag: on a cartoon the person on a character *is* its voice, which is all TheTVDB's page
shows ("character art, the person under it"). Anime entries are usually copied by editors from
AniDB / MyAnimeList. Western animation is there too (The Simpsons, Pixar films), as complete as
its editors made it.

## Sources, in the order the worker asks

| Source | Covers | Gives | Lacks |
| --- | --- | --- | --- |
| MyAnimeList via Jikan `GET /v4/anime/{mal}/characters` | anime | character art, Main / Supporting, favourites, voice actors **per language** with photos | Russian names; names are "Family, Given" |
| Shikimori `GET /api/animes/{mal}/roles` | anime (MAL ids) | Russian character and person names (`russian`), character art | which seiyuu voices which character: characters and people are separate rows |
| TheTVDB v4 `GET /series/{id}/extended`, `/movies/{id}/extended` → `characters[]` | any animation the editors filled | `name`, `image` (character art), `personName`, `personImgURL`, `peopleId`, `type` (3 actor, 4 guest star, 1/2/5–11 crew), `isFeatured`, `sort` | Russian names; a voice flag |
| TMDB credits (already in the card) | everything | voice cast with photos, `character` like «Woody (voice)» | character art |
| Kinopoisk staff `VOICE_DIRECTOR` («Актёры дубляжа») | Russian dubs | Russian dub actors | not checked whether each names its character — next step for «кто озвучивал по-русски» |
| AniList `Media.characters { voiceActors(language:) }` | anime | the same as Jikan, plus more languages | blocks the worker's egress (403): device only |

The worker uses MAL + Shikimori when the title has a MAL id, else TheTVDB (series by the TVDB id
the title entity holds, a film or a series without one by IMDb id through `/search/remoteid`).
The app falls back to TMDB's voice cast when the worker has nothing, and matches each voice to
the title's cast by name to show the Russian name and open the same person page.

## Answer

```json
{ "source": "mal",
  "characters": [
    { "name": "Edward Elric", "name_ru": "Эдвард Элрик", "image": "https://cdn.myanimelist.net/…",
      "main": true, "mal": 11,
      "voices": [ { "name": "Romi Park", "name_ru": "Роми Пак", "image": "…", "lang": "ja", "mal": 2 } ] } ] }
```

`source: null, characters: []` when nobody has the title. A failed source is not cached.
