# What's New entries

Add **one JSON file per visible change**. Do not edit
`../../whats-new.json` — that file is a frozen legacy archive.

## Filename

`YYYY-MM-DD-short-slug.json` — date plus a unique slug so parallel PRs never
collide. Example: `2026-11-26-actor-search.json`.

## Schema

```json
{
  "date": "2026-11-26",
  "ru": ["Короткий пользовательский пункт."],
  "en": ["Short user-facing bullet."]
}
```

- **No `version`.** The marketing version comes from `date` and
  `../versions.json` (the first day of each version). Hand-written versions went stale
  after the 1.0 → 1.0.1 bump. An explicit `version` is only for an old entry whose date
  sits on the wrong side of a bump; never add one to a new entry.
- `date` — ISO date of the day the change lands; picks the version and sorts (newest first).
- `ru` / `en` — arrays; one bullet is fine. Several related bullets may share one file.
- Optional `id` — defaults to the filename stem when omitted.

## Bumping MARKETING_VERSION

Nothing to do by hand. When the bump reaches `main`,
`.github/workflows/whats-new-versions.yml` runs `.github/scripts/whats-new-versions.py`,
which adds `{"version": "<new>", "since": "<day of the bump commit>"}` to
`../versions.json` and commits it. The script can also be run locally.

The `WhatsNew` folder is an Xcode **folder reference**: new files under `entries/`
are bundled automatically — no `project.pbxproj` edit.
