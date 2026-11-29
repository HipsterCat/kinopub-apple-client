/**
 * Which titles had their pictures changed by an admin, so every device drops what it
 * cached for them.
 *
 *   GET /v1/artwork/edits?since={ms}  →  { now, edits: [[kinopubId, atMs], …] }
 *
 * The image route answers `/img/{kind}/by/kinopub/{id}` with a redirect to today's file,
 * but the app keeps the bytes under that discovery URL (Nuke disk cache) and asked again
 * only once a day; the edit token after «Сохранить» lived only on the page that saved it.
 * So a pick showed in the picture sheet (read from here) while the hero, the banner and
 * the other devices kept drawing the old file (Sasha 2026-11-29, «Остров забвения»).
 * The app reads this list at launch and on return to foreground and puts `edit=w{atMs}`
 * on that title's image URLs: the same token on every device, so the edge cache is shared.
 *
 * Rows live in D1 `artwork_edit` (pick, upload, forget, refresh that changed files).
 * The first read fills it with every title that already has an admin pin in c2_image,
 * so picks made before this existed are dropped from device caches too.
 */

const SCHEMA = `CREATE TABLE IF NOT EXISTS artwork_edit (
  kinopub_id INTEGER PRIMARY KEY,
  at INTEGER NOT NULL
)`;

let ready = null;

async function ensure(db) {
  if (!ready) {
    ready = (async () => {
      await db.prepare(SCHEMA).run();
      const row = await db.prepare("SELECT COUNT(*) AS n FROM artwork_edit").first();
      if (Number(row?.n || 0) > 0) return;
      await db.prepare(
        `INSERT OR IGNORE INTO artwork_edit (kinopub_id, at)
         SELECT DISTINCT kinopub_id, ? FROM c2_image
         WHERE source IN ('admin', 'upload')
           AND person_id IS NULL AND season IS NULL AND episode IS NULL`,
      ).bind(Date.now()).run();
    })().catch((error) => { ready = null; throw error; });
  }
  return ready;
}

/** Notes that title `id`'s pictures changed now. A D1 failure never fails the admin call. */
export async function recordArtworkEdit(env, id, now = Date.now()) {
  const db = env?.CATALOG;
  if (!db) return;
  try {
    await ensure(db);
    await db.prepare(
      "INSERT INTO artwork_edit (kinopub_id, at) VALUES (?, ?) ON CONFLICT(kinopub_id) DO UPDATE SET at = excluded.at",
    ).bind(Number(id), now).run();
  } catch (error) {
    console.warn("artwork_edit", id, error?.message || error);
  }
}

export async function handleArtworkEdits(url, env) {
  const db = env?.CATALOG;
  const now = Date.now();
  if (!db) return respond({ now, edits: [] });
  const since = Math.max(0, Number(url.searchParams.get("since")) || 0);
  try {
    await ensure(db);
    const { results } = await db.prepare(
      "SELECT kinopub_id, at FROM artwork_edit WHERE at > ? ORDER BY at LIMIT 10000",
    ).bind(since).all();
    return respond({ now, edits: (results || []).map((row) => [Number(row.kinopub_id), Number(row.at)]) });
  } catch (error) {
    return respond({ error: "unavailable", message: String(error?.message || error) }, 503);
  }
}

/** Test hook: forget that the table was checked (each test gets a fresh database). */
export function resetArtworkEditsForTests() { ready = null; }

function respond(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      // Short: a pick on one device should reach the others on their next launch.
      "Cache-Control": "public, max-age=15",
      "Access-Control-Allow-Origin": "*",
    },
  });
}
