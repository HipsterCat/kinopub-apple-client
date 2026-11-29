import assert from "node:assert/strict";
import { test } from "node:test";
import { d1 } from "./d1.testing.js";
import { runTvoeCatalog, sitemapSlugs, titleRow } from "./tvoecatalog.js";

const ID_A = "6a0c350f1910d721c17d77dd";
const ID_B = "63bd5e6823c814afb608faac";

function kv() {
  const map = new Map();
  return { get: async (k, o) => (map.has(k) ? (o?.type === "json" ? JSON.parse(map.get(k)) : map.get(k)) : null),
           put: async (k, v) => { map.set(k, v); }, map };
}

function sitemap(slugs) {
  const filters = Array.from({ length: 120 }, (_, i) => `<url><loc>https://tvoe.live/filmy/dramy/${2000 + i}</loc></url>`);
  return `<urlset>${slugs.map((s) => `<url><loc>https://tvoe.live/p/${s}</loc></url>`).join("")}${filters.join("")}</urlset>`;
}

test("sitemap: title pages only, filter pages left out", () => {
  const xml = sitemap(["fonari", "anatomiya-skandala"]) + "<loc>https://tvoe.live/</loc>";
  assert.deepEqual(sitemapSlugs(xml), ["fonari", "anatomiya-skandala"]);
});

test("page data → row: id, slug, catalogue category, year", () => {
  const row = titleRow("fonari", { pageProps: { data: { _id: ID_A, name: "Фонари", origName: "Lanterns",
    dateReleased: "2026-08-16", categoryAlias: "serials" } } });
  assert.deepEqual(row, { id: ID_A, alias: "fonari", category: "serialy", name: "Фонари", orig_name: "Lanterns", year: 2026 });
  assert.equal(titleRow("x", { notFound: true }), null);
});

test("cron: sitemap stored, known titles skip the request, new ones resolved, cards follow the slug", async () => {
  const db = d1();
  const env = { CATALOG: db, DOCUMENTS: kv(), RU_PROXY: "http://u:p@1.2.3.4:80" };
  // 120 known slugs (seeded from the API), one new, one gone.
  const known = Array.from({ length: 120 }, (_, i) => `known-${i}`);
  db.sqlite.exec(`CREATE TABLE IF NOT EXISTS tvoe_title (id TEXT PRIMARY KEY, alias TEXT NOT NULL UNIQUE, category TEXT,
    name TEXT, orig_name TEXT, year INTEGER, found_at TEXT, seen_at TEXT, detail_at TEXT)`);
  known.forEach((alias, i) => db.sqlite.prepare("INSERT INTO tvoe_title (id, alias, detail_at) VALUES (?, ?, ?)")
    .run(i.toString(16).padStart(24, "0"), alias, "2026-11-28T00:00:00.000Z"));
  db.sqlite.exec(`INSERT INTO c2_card (kinopub_id, tvoe_id) VALUES (1, '${"0".repeat(24)}'), (2, '${ID_A}')`);
  const asked = [];
  const fetcher = async (_env, url) => {
    asked.push(url);
    if (url.endsWith("/sitemap.xml")) return new Response(sitemap([...known, "fonari", "mashinist"]));
    if (url === "https://tvoe.live/") return new Response('<script id="__NEXT_DATA__">{"buildId":"B1"}</script>');
    if (url.endsWith("/p/fonari.json")) {
      return Response.json({ pageProps: { data: { _id: ID_A, name: "Фонари", dateReleased: "2026-08-16", categoryAlias: "serials" } } });
    }
    return new Response('{"notFound":true}', { status: 404 });
  };
  const report = await runTvoeCatalog(env, Date.parse("2026-11-29T12:00:00Z"), { fetcher, pause: async () => {} });
  assert.equal(report.sitemap, 122);
  assert.deepEqual(report.resolved.map((r) => r.alias).sort(), ["fonari", "mashinist"]);
  assert.ok(!asked.some((u) => u.includes("known-")), "known titles are not asked");
  // A 404 re-reads the build id once per run, not once per slug.
  assert.equal(asked.filter((u) => u === "https://tvoe.live/").length, 2);
  const cards = db.sqlite.prepare("SELECT kinopub_id, tvoe_alias FROM c2_card ORDER BY kinopub_id").all();
  assert.deepEqual(cards.map((c) => c.tvoe_alias), ["known-0", "fonari"]);
  const gone = db.sqlite.prepare("SELECT status FROM tvoe_slug WHERE alias = 'mashinist'").get();
  assert.equal(gone.status, 404);
  // A resolved title keeps its full card at once.
  const card = JSON.parse(db.sqlite.prepare("SELECT data FROM tvoe_detail WHERE id = ?").get(ID_A).data);
  assert.equal(card.name, "Фонари");

  // Next run within the day: no sitemap, nothing left to resolve.
  asked.length = 0;
  const again = await runTvoeCatalog(env, Date.parse("2026-11-29T12:15:00Z"), { fetcher, pause: async () => {} });
  assert.deepEqual(again, {});
  assert.equal(asked.length, 0);
});

test("cron: nothing without the proxy", async () => {
  assert.deepEqual(await runTvoeCatalog({ CATALOG: d1(), DOCUMENTS: kv() }), { skipped: "no RU_PROXY" });
});

test("cron: full cards for titles without one, ours first; reviews dropped, episodes slim", async () => {
  const db = d1();
  const env = { CATALOG: db, DOCUMENTS: kv(), RU_PROXY: "http://u:p@1.2.3.4:80" };
  await env.DOCUMENTS.put("tvoe:catalog", JSON.stringify({ sitemapAt: Date.parse("2026-11-29T11:00:00Z"), buildId: "B1" }));
  db.sqlite.exec(`CREATE TABLE IF NOT EXISTS tvoe_title (id TEXT PRIMARY KEY, alias TEXT NOT NULL UNIQUE, category TEXT,
    name TEXT, orig_name TEXT, year INTEGER, found_at TEXT, seen_at TEXT, detail_at TEXT)`);
  db.sqlite.exec(`INSERT INTO tvoe_title (id, alias) VALUES ('${ID_B}', 'anatomiya-skandala'), ('${ID_A}', 'fonari')`);
  db.sqlite.exec(`INSERT INTO c2_card (kinopub_id, tvoe_id) VALUES (5, '${ID_A}')`);
  const asked = [];
  const fetcher = async (_env, url) => {
    asked.push(url);
    const id = url.includes("fonari") ? ID_A : ID_B;
    return Response.json({ pageProps: { data: { _id: id, name: "N", dateReleased: "2022-01-01", categoryAlias: "films",
      reviews: { totalSize: 7, items: [{ review: "x" }] },
      videos: { seasons: [[{ _id: "e1", nameForUser: "1 серия", src: "/x.m3u8", qualities: [1] }]] } } } });
  };
  const report = await runTvoeCatalog(env, Date.parse("2026-11-29T12:00:00Z"), { fetcher, pause: async () => {} });
  assert.deepEqual(report.details.map((d) => d.alias), ["fonari", "anatomiya-skandala"]);
  const card = JSON.parse(db.sqlite.prepare("SELECT data FROM tvoe_detail WHERE id = ?").get(ID_A).data);
  assert.equal(card.reviews, undefined);
  assert.equal(card.reviewsCount, 7);
  assert.deepEqual(card.videos.seasons, [[{ _id: "e1", nameForUser: "1 серия" }]]);
  const row = db.sqlite.prepare("SELECT year, category, detail_at FROM tvoe_title WHERE id = ?").get(ID_B);
  assert.deepEqual([row.year, row.category, row.detail_at], [2022, "filmy", "2026-11-29T12:00:00.000Z"]);
});
