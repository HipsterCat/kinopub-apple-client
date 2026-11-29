#!/usr/bin/env python3
"""Fill the live D1 catalog from the local databases without losing what D1 has.

    python3 merge_d1.py --backup data/d1-backup-2026-11-29.sql            # dry run: stats + SQL
    python3 merge_d1.py --backup data/d1-backup-2026-11-29.sql --apply    # + wrangler d1 execute

Never drops or overwrites (Sasha 2026-11-29). upload_card2.py replaces the c2_* tables
and would wipe what the worker wrote itself (cards built on the worker, image picks,
episodes, Kinopoisk data); this script only adds:

- c2_card: a local card missing from D1 is inserted; for a card in both, a column
  empty in D1 and set locally is filled. A value D1 holds is never changed.
- c2_season, c2_episode, c2_billing, c2_billing_role, c2_cast_count, c2_person,
  c2_top_episode, c2_network: rows whose key D1 lacks are inserted.
- c2_image: a (kinopub_id, kind, url) D1 lacks is inserted.
- kp_fetch: every Kinopoisk id the Mac crawler stored (tools/kinopoisk-metadata
  data/kinopoisk.db kp_films with a name) is marked `local`, so the worker's cron
  fetches never-seen ids first and refreshes these last (src/kinopoisk.js).

The comparison runs against a D1 export (`npx wrangler d1 export kinopub-catalog
--remote --output data/d1-backup-….sql`), loaded into a scratch SQLite file, so the
SQL only carries real changes. Run it right after the export: a row the worker writes
in between is not lost (inserts are OR IGNORE, fills keep `IS NULL` guards), it just
is not compared.
"""

from __future__ import annotations

import argparse
import sqlite3
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
DATA = ROOT / "data"
CARD = DATA / "card-2.db"
KINOPOISK = ROOT.parent / "kinopoisk-metadata" / "data" / "kinopoisk.db"
WORKER = ROOT.parent.parent / "workers" / "tmdb-proxy"
DB_NAME = "kinopub-catalog"

# local table → (D1 table, key columns). None = whole-row identity by the given columns.
KEYED = {
    "season": ("c2_season", ["kinopub_id", "number"]),
    "episode": ("c2_episode", ["kinopub_id", "season", "number"]),
    "billing": ("c2_billing", ["kinopub_id", "section", "position"]),
    "billing_role": ("c2_billing_role", ["kinopub_id", "section", "position", "role_ord"]),
    "cast_count": ("c2_cast_count", ["kinopub_id", "section"]),
    "person": ("c2_person", ["person_id"]),
    "top_episode": ("c2_top_episode", ["kinopub_id", "rank"]),
    "network": ("c2_network", ["kinopub_id", "tmdb_id"]),
    "image": ("c2_image", ["kinopub_id", "kind", "url"]),
}

KP_FETCH_DDL = """CREATE TABLE IF NOT EXISTS kp_fetch (
  kinopoisk_id INTEGER PRIMARY KEY, kinopub_id INTEGER, state TEXT NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT, next_at TEXT, fetched_at TEXT
);"""


def literal(value) -> str:
    if value is None:
        return "NULL"
    if isinstance(value, bool):
        return "1" if value else "0"
    if isinstance(value, (int, float)):
        return repr(value)
    return "'" + str(value).replace("'", "''") + "'"


def empty(value) -> bool:
    return value is None or (isinstance(value, str) and value.strip() == "")


def load_backup(dump: Path, scratch: Path) -> sqlite3.Connection:
    if scratch.exists():
        scratch.unlink()
    db = sqlite3.connect(scratch)
    sql = dump.read_text(encoding="utf-8")
    # Cloudflare's internal table cannot be created by hand; nothing to compare there.
    lines = [line for line in sql.splitlines() if "_cf_KV" not in line]
    db.executescript("\n".join(lines))
    db.row_factory = sqlite3.Row
    return db


def columns(db: sqlite3.Connection, table: str) -> list[str]:
    return [row[1] for row in db.execute(f"PRAGMA table_info({table})")]


def merge_cards(local, remote, out, stats):
    local_cols = columns(local, "card")
    remote_cols = set(columns(remote, "c2_card"))
    shared = [name for name in local_cols if name in remote_cols]
    held = {row["kinopub_id"]: row for row in remote.execute("SELECT * FROM c2_card")}
    inserted = filled = cells = 0
    for row in local.execute(f"SELECT {', '.join(shared)} FROM card"):
        current = held.get(row["kinopub_id"])
        if current is None:
            names = [name for name in shared if not empty(row[name])]
            out.append(
                f"INSERT OR IGNORE INTO c2_card ({', '.join(names)}) VALUES "
                f"({', '.join(literal(row[name]) for name in names)});"
            )
            inserted += 1
            continue
        gaps = [name for name in shared
                if name not in ("kinopub_id", "updated_at") and empty(current[name]) and not empty(row[name])]
        if not gaps:
            continue
        sets = ", ".join(
            f"{name} = CASE WHEN {name} IS NULL OR {name} = '' THEN {literal(row[name])} ELSE {name} END"
            for name in gaps
        )
        out.append(f"UPDATE c2_card SET {sets} WHERE kinopub_id = {row['kinopub_id']};")
        filled += 1
        cells += len(gaps)
    stats["c2_card"] = {"inserted": inserted, "filled_cards": filled, "filled_cells": cells,
                        "remote": len(held)}


def merge_keyed(local, remote, out, stats):
    local_tables = {row[0] for row in local.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    remote_tables = {row[0] for row in remote.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    for name, (target, key) in KEYED.items():
        if name not in local_tables or target not in remote_tables:
            stats[target] = {"skipped": "table missing locally or in D1"}
            continue
        shared = [c for c in columns(local, name) if c in set(columns(remote, target))]
        if not all(k in shared for k in key):
            stats[target] = {"skipped": f"key {key} not in both"}
            continue
        held = {tuple(row) for row in remote.execute(f"SELECT {', '.join(key)} FROM {target}")}
        added = 0
        for row in local.execute(f"SELECT {', '.join(shared)} FROM {name}"):
            ident = tuple(row[k] for k in key)
            if ident in held:
                continue
            held.add(ident)
            names = [c for c in shared if row[c] is not None]
            if target == "c2_image":
                cond = " AND ".join(f"{k} = {literal(row[k])}" for k in key)
                out.append(
                    f"INSERT INTO c2_image ({', '.join(names)}) SELECT "
                    f"{', '.join(literal(row[c]) for c in names)} "
                    f"WHERE NOT EXISTS (SELECT 1 FROM c2_image WHERE {cond});"
                )
            else:
                out.append(
                    f"INSERT OR IGNORE INTO {target} ({', '.join(names)}) VALUES "
                    f"({', '.join(literal(row[c]) for c in names)});"
                )
            added += 1
        stats[target] = {"inserted": added, "remote": len(held) - added}


def mark_crawled(remote, out, stats):
    if not KINOPOISK.exists():
        stats["kp_fetch"] = {"skipped": f"missing {KINOPOISK}"}
        return
    kp = sqlite3.connect(f"file:{KINOPOISK}?mode=ro", uri=True)
    named = {
        int(row[0]): row[1]
        for row in kp.execute(
            "SELECT kinopoisk_id, fetched_at FROM kp_films "
            "WHERE COALESCE(name_ru, '') <> '' OR COALESCE(name_en, '') <> '' OR COALESCE(name_original, '') <> ''"
        )
    }
    kp.close()
    by_kp = {}
    for row in remote.execute("SELECT kinopub_id, kinopoisk_id FROM c2_card WHERE kinopoisk_id IS NOT NULL"):
        try:
            by_kp.setdefault(int(row["kinopoisk_id"]), row["kinopub_id"])
        except (TypeError, ValueError):
            continue
    out.append(KP_FETCH_DDL)
    marked = 0
    for kp_id, fetched in named.items():
        out.append(
            "INSERT OR IGNORE INTO kp_fetch (kinopoisk_id, kinopub_id, state, attempts, last_error, fetched_at) "
            f"VALUES ({kp_id}, {literal(by_kp.get(kp_id))}, 'local', 0, 'Mac crawler', {literal(fetched)});"
        )
        marked += 1
    stats["kp_fetch"] = {"marked_local": marked, "with_card": sum(1 for k in named if k in by_kp)}


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--backup", required=True, type=Path, help="wrangler d1 export of kinopub-catalog")
    parser.add_argument("--out", type=Path, default=DATA / "merge-d1.sql")
    parser.add_argument("--apply", action="store_true", help="run the SQL on the remote D1")
    args = parser.parse_args()
    if not CARD.exists():
        sys.exit(f"missing {CARD}")

    remote = load_backup(args.backup, DATA / "d1-backup.scratch.db")
    local = sqlite3.connect(f"file:{CARD}?mode=ro", uri=True)
    local.row_factory = sqlite3.Row
    out: list[str] = []
    stats: dict = {}
    merge_cards(local, remote, out, stats)
    merge_keyed(local, remote, out, stats)
    mark_crawled(remote, out, stats)
    args.out.write_text("\n".join(out) + "\n", encoding="utf-8")
    for table, numbers in stats.items():
        print(f"{table}: {numbers}")
    print(f"{len(out)} statements → {args.out} ({args.out.stat().st_size / 1e6:.1f} MB)")
    if args.apply:
        subprocess.run(
            ["npx", "wrangler", "d1", "execute", DB_NAME, "--remote", "--yes", f"--file={args.out.resolve()}"],
            cwd=WORKER, check=True,
        )


if __name__ == "__main__":
    main()
