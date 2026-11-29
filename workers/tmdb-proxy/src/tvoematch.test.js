import assert from "node:assert/strict";
import { test } from "node:test";
import { d1 } from "./d1.testing.js";
import { TITLE_SCHEMA } from "./titles.js";
import { KINOPUB_SCHEMA } from "./kinopub.js";
import { pickCards, runTvoeMatch } from "./tvoematch.js";

function kv() {
  const map = new Map();
  return { get: async (k, o) => (map.has(k) ? (o?.type === "json" ? JSON.parse(map.get(k)) : map.get(k)) : null),
           put: async (k, v) => { map.set(k, v); }, map };
}

test("pick: name and year, then kind, then running time; 3D and flat cards are one film", () => {
  const cards = [
    { id: 1, type: "serial", title_ru: "Фонари", title_original: "Lanterns", year: 2026 },
    { id: 2, type: "movie", title_ru: "Фонари", title_original: "Lanterns", year: 2026 },
    { id: 3, type: "movie", title_ru: "Дом", title_original: "Home", year: 2015, runtime_min: 94 },
    { id: 4, type: "3D", title_ru: "Дом", title_original: "Home", year: 2015, runtime_min: 94 },
    { id: 5, type: "movie", title_ru: "Дом", title_original: "House", year: 2015, runtime_min: 130 },
  ];
  assert.deepEqual(pickCards({ name: "Фонари", orig_name: "Lanterns", year: 2026, category: "serialy" }, cards), [1]);
  assert.deepEqual(pickCards({ name: "Фонари", orig_name: null, year: null, category: "filmy" }, cards, null, 2026), [2]);
  assert.deepEqual(pickCards({ name: "Дом", orig_name: null, year: 2015, category: "filmy" }, cards), [], "two films called «Дом»");
  assert.deepEqual(pickCards({ name: "Дом", orig_name: null, year: 2015, category: "filmy" }, cards, 95), [3, 4]);
  assert.deepEqual(pickCards({ name: "Фонари", orig_name: "Lanterns", year: 2020, category: "serialy" }, cards), [], "another year");
});

test("cron: an unlinked TVOE title gets its kino.pub card as title keys; linked ones are left alone", async () => {
  const db = d1();
  for (const sql of [...TITLE_SCHEMA, ...KINOPUB_SCHEMA]) db.sqlite.exec(sql);
  db.sqlite.exec(`INSERT INTO tvoe_title (id, alias, category, name, orig_name, year) VALUES
    ('a1', 'fonari', 'serialy', 'Фонари', 'Lanterns', 2026),
    ('a2', 'anora', 'filmy', 'Анора', 'Anora', 2024)`);
  db.sqlite.exec(`INSERT INTO c2_card (kinopub_id, type, title_ru, year, tvoe_id, tvoe_alias) VALUES (9, 'movie', 'Анора', 2024, 'a2', 'anora')`);
  db.sqlite.exec(`INSERT INTO kinopub_item (id, type, title, year, first_seen, last_changed)
    VALUES (111, 'serial', 'Фонари / Lanterns', 2026, 'x', 'x')`);
  const env = { CATALOG: db, DOCUMENTS: kv() };
  const report = await runTvoeMatch(env, Date.parse("2026-11-29T12:00:00Z"));
  assert.deepEqual(report, { checked: 1, matched: 1 });
  const keys = db.sqlite.prepare(`SELECT source, value, method FROM title_key
    WHERE title_id = (SELECT title_id FROM title_key WHERE source = 'kinopub' AND value = '111') ORDER BY source`).all();
  assert.deepEqual(keys.map((k) => [k.source, k.value, k.method]),
    [["kinopub", "111", "kinopub"], ["tvoe", "a1", "match"], ["tvoe_alias", "fonari", "match"]]);
  assert.deepEqual(await runTvoeMatch(env, Date.parse("2026-11-29T12:15:00Z")), { matched: 0, lap: true });
  assert.deepEqual(await runTvoeMatch(env, Date.parse("2026-11-29T12:30:00Z")), { skipped: "lap done" }, "a day until the next lap");
});
