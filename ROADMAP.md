# Roadmap → Asana

The Asana project was recreated on 2026-11-30 (the old one was lost); links to old subtasks now open the project.

**This file is no longer maintained.** Since 2026-10-18 every planned item, open question, finding
and follow-up lives in Asana, project
[Kinopub Engineering project plan](https://app.asana.com/1/1220948626756087/project/1221004574783280):
one task per feature or section, each item a subtask. Done work is a completed subtask with its PR
or commit; research findings and measured API facts go into the subtask's description.

**For agents (Claude, Cursor, Grok, anyone):** do not add checklists or "next" lists to any `.md`
file in this repo. New work, a defect you park, a decision you need — make it an Asana subtask
of the matching task below (Russian names, like the existing ones), or ask Sasha where it goes if
none fits. If you cannot reach Asana, say so in your reply and list the items there instead.

| Feature / section | Asana task |
| --- | --- |
| Title page (hero, sections, seasons, backdrop) | [Страница тайтла](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221026253596261) |
| Library | [Library](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221004574688989) |
| Search | [Search](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221004574804985) |
| Home rows | [Home page unlimited sections](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221002891254842) |
| Home banner | [Home page featured banners](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221014884816420) |
| Player | [Player](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221009112978063) |
| Player Up Next | [Player up next block](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221002891129456) |
| Skip intro / recap / credits, chapters | [Пропуск заставки, рекапа и титров](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221014885393604) |
| Live TV | [TV](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221009112444419) |
| kino.pub catalogue: collections, people, genres, filters | [Каталог kino.pub](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221009112978095) |
| Activation, Settings, app shell | [Вход, настройки и оболочка](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221002890937753) |
| External metadata, worker, `/v1/title`, recommendations | [Метаданные и обогащение](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221016875321702) |
| Title matching across ids, source research | [Сопоставление тайтлов и источники](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221002891132144) |
| Caches, media model, `@Observable`, data-backbone | [Данные и архитектура](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221009113027942) |
| Atoms, TypeScale, accessibility, light theme | [Дизайн-система и доступность](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221002891314280) |
| Top Shelf | [Top Shelf](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221004575016432) |
| Tests and CI | [Тесты и CI](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221016875356574) |
| iOS / iPadOS / macOS | [iOS, iPadOS и macOS](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221014885392220) |
| Advanced subtitles | [Продвинутые субтитры](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221026253569159) |
| Skeletons | [Skeletons](https://app.asana.com/1/1220948626756087/project/1221004574783280/task/1221014885204142) |

**Decided behavior** stays in [docs/product/](docs/product/), durable engineering rules in
[AGENTS.md](AGENTS.md), what is active in [CURRENT.md](CURRENT.md), viewer-facing notes in
[docs/product/whats-new.md](docs/product/whats-new.md). There is no `CHANGELOG.md`.

The old staged roadmap (stages 1–8, with every ticked box) is in git history: `git show
08e1090e:ROADMAP.md`. Every open box in it was checked against the code on 2026-10-18 and moved to
the tasks above; the ones already done were filed as completed subtasks.
