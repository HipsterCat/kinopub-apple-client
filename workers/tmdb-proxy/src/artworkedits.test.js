import assert from "node:assert/strict";
import { test } from "node:test";
import { handleAdmin } from "./admin.js";
import { handleArtworkEdits, resetArtworkEditsForTests } from "./artworkedits.js";
import { d1 } from "./d1.testing.js";

function env(catalog) {
  const documents = {};
  return {
    ADMIN_TOKEN: "secret",
    CATALOG: catalog,
    DOCUMENTS: {
      async get(key, opts) { const raw = documents[key]; return raw == null ? null : (opts?.type === "json" ? raw : JSON.stringify(raw)); },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
}

async function edits(e, since = 0) {
  const response = await handleArtworkEdits(new URL(`https://x.test/v1/artwork/edits?since=${since}`), e);
  return response.json();
}

test("old admin pins are listed on the first read", async () => {
  resetArtworkEditsForTests();
  const db = d1();
  db.sqlite.prepare("INSERT INTO c2_image (kinopub_id, kind, lang, url, source) VALUES (?, ?, ?, ?, ?)")
    .run(42, "logo", "ru", "https://image.tmdb.org/t/p/original/a.png", "admin");
  db.sqlite.prepare("INSERT INTO c2_image (kinopub_id, kind, lang, url, source) VALUES (?, ?, ?, ?, ?)")
    .run(43, "logo", "ru", "https://image.tmdb.org/t/p/original/b.png", "tmdb");
  const body = await edits(env(db));
  assert.deepEqual(body.edits.map(([id]) => id), [42]);
});

test("a pick lists its title with a newer time, and since= skips older edits", async () => {
  resetArtworkEditsForTests();
  const db = d1();
  const e = env(db);
  const before = (await edits(e)).now;
  const response = await handleAdmin(new Request("https://x.test/admin/kinopub/7/pick", {
    method: "POST",
    headers: { Authorization: "Bearer secret", "Content-Type": "application/json" },
    body: JSON.stringify({ logo: "https://image.tmdb.org/t/p/original/pick.png", logo_lang: "ru" }),
  }), e);
  assert.equal(response.status, 200);
  const body = await edits(e, before - 1);
  assert.deepEqual(body.edits.map(([id]) => id), [7]);
  assert.ok(body.edits[0][1] >= before);
  assert.deepEqual((await edits(e, body.edits[0][1])).edits, []);
});
