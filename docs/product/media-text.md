# Media text — how a fact is worded, per surface

One wording per fact and length, in both languages. Implemented once in `PiraticMedia`
(`EpisodeText`, `SeasonText`, `RuntimeText`, `RemainingText`); which surface uses which
length is `MediaSurface` — the one table. A difference between two surfaces is a row there,
never a second helper. Everything below is **prd** (user, 2026-10-03) unless tagged.

## Lengths

Every formatter has three: **short** (a chip, a capsule, a corner), **medium** (a subtitle
line), **long** (spelled out). **VoiceOver always reads long**, whatever the screen shows.

## Episode

| | en | ru |
| --- | --- | --- |
| short | `S1 E1` | `1 сезон, 1 серия` |
| medium | `Season 1, Episode 1` · `S1 E1: Name` | `1 сезон, 1 серия` · `1 сезон, 1 серия: Name` |
| long | `Season 1, Episode 1` · `Season 1, Episode 1: Name` | as medium |

When the only known season is the first, omit it from the reference. Continue Watching and Up
Next show `2: Name` with a title, or `Episode 2` / `2 серия` when no title is available. Episode
cards on a season's own rail use the same wording. For a series with multiple seasons, Continue
Watching and Up Next show `S2 E3: Name` / `2 сезон, 3 серия: Name` and omit the colon for unnamed
episodes. Treat placeholder titles such as «Эпизод 1» as unnamed. Prefer the app's language
when both names are available. When only one real name is available, show it in either
interface language (Sasha, 2026-11-27).

## Season on its own

`Season 2` / `S2`; ru `2 сезон`.

**The season line above the episode rail** (Sasha, 2026-10-11) says the word — `Season` / `Сезон` —
and then numbers, never kino.pub's own season titles («Сезон 2», or none). The numbers are the real
ones (the number in kino.pub's title when it re-numbers from 1), so they sit beside TMDB's. A show
with one season has no numbers to choose from and reads `Season 1` / `Сезон 1`. The line is the
same height either way. The word is always the secondary colour. On tvOS the numbers are system
list cells and take the cell's own focused and selected looks, like the Library's sidebar (Sasha,
2026-10-11); elsewhere the selected one is filled. Seasons kino.pub does not have say so after the number — a filled clock for one
still to come, a lock for one TMDB lists and kino.pub lacks — in the secondary colour, and a run of
them is one stop: `4–7`, `19–20`.

## Runtime

| | ru | en |
| --- | --- | --- |
| short | `1ч 53м` · `53м` | `1h 53m` · `53m` |
| medium | `1ч 53 мин` · `53 мин` | `1h 53 min` · `53 min` |
| long | `1 час 53 минуты` | `1 hour, 53 minutes` |

Long is the system's (`Duration.UnitsFormatStyle`), so its plural forms and punctuation
are Foundation's. Rounded to the minute; under a minute is one. Past a day short and medium
count days (`1д 12ч 4м`). Time left: `Ещё 53 мин` / `53 min left`.

## Surfaces

| Surface | Episode | Runtime |
| --- | --- | --- |
| Player subtitle | medium | — |
| Hero capsules | short | medium (time left) |
| Continue Watching card | short with episode title when available | short |
| Up Next tile (player) | short + `: Name` | short |
| Episode tile on the detail page | `7: Name` · `7 серия` | short |
| History row, context menu, settings row | short | — |
| Corner time chip, detail meta line | — | short |

**The corner time chip on a still tile (tvOS)** — prd, Sasha, 2026-10-11: always shown, not only
under focus, on every tile without a progress bar, watched or not; a tile in progress shows the bar
instead. It sits on the same dark pill as the «Просмотрено» badge — bare, it did not read over the art.

## Follow, bookmarks, progress

- **Follow is a series' alone**; a film is kept with bookmarks, and has no follow or
  watchlist. Hero: «Отслеживать» / «Отслеживаю»; menu: «Отслеживать» / «Не отслеживать».
- **A bookmark folder's header count** is `Всего 694` / `Total 694` (`TotalCountText`),
  never the bare number.
- **Downloaded is progress, like watched**: a series or a season shows how much of it is
  watched and how much is on the device, as a ring or a percentage (`ViewerState`'s
  `watchedEpisodes` / `downloadedEpisodes`). **Only whole episodes count as watched**, and a
  series or season shows no runtime there; partial downloads count by their progress.

## Genres on a card

**One**, the primary — as the player says (D7, 2026-10-04). Which one is primary:
[media-presentation.md](media-presentation.md). **Animation and anime are said as the
kind**, the same word the title page leads with: «Мультфильм» / «Мультсериал», «Аниме» /
«Аниме-сериал», never «Анимация» (`MediaCard.genreWord`, 2026-11-29).


## Person shelves

Headers of the title page's author and cast shelves name the people **in Russian case** (Sasha,
2026-11-30): «Ещё от Кевина Брайта и Гари Хэлворсона» (author, genitive), «Ещё с Александром
Незлобиным» (film cast, instrumental), «При участии Майкла Че» (stand-up, genitive). Two names
are joined by the system list format («и»). Declension is `RussianPersonName` (PiraticMedia,
petrovich rules); a name is declined only when its gender is **known** (curated first-name lists,
petrovich exceptions, a patronymic, a Russian ending) or when both genders read the same
(«Дженнифер Энистон», «Хаяо Миядзаки»). Otherwise — and for every name in English — the header
needs no case:

| Shelf | Declined | Not declinable | English |
| --- | --- | --- | --- |
| Author | `Ещё от Кевина Брайта` | `Ещё от режиссёра` / `Ещё от этих создателей` | `More by This Director` |
| Film cast | `Ещё с Томом Холландом` | `Другие роли: Мишель Уильямс` | `More with Tom Holland` |
| Stand-up | `При участии Майкла Че` | `Ещё от комика` | `More by This Comedian` |
| Concert | — (often a band) | `Ещё от исполнителя` | `More by This Artist` |

The tvOS *Similar* subheadings stay role-worded («От этого режиссёра»).
