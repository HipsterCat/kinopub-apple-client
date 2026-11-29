#!/usr/bin/env python3
"""SakhTV catalogue crawl (titles.jsonl) -> D1 sakhtv_title, for «Где смотреть».

The crawl runs on a Mac (the cloud cannot reach sakh.tv): one JSON line per title, ids taken from
each title's page, never from lists (their kp/imdb ids are decoys, docs/providers/sakhtv.md).
This writes an idempotent SQL file (CREATE IF NOT EXISTS + INSERT OR REPLACE) and, with
--execute, runs it on the remote D1. Only catalogue facts go in: no token, no account data,
no stream URLs.

  python3 tools/sakhtv/load_d1.py /tmp/sakhtv/db/titles.jsonl            # writes sakhtv.sql
  python3 tools/sakhtv/load_d1.py /tmp/sakhtv/db/titles.jsonl --execute  # + wrangler d1 execute
"""
import argparse
import datetime
import json
import pathlib
import re
import subprocess
import sys

WORKER = pathlib.Path(__file__).resolve().parents[2] / "workers" / "tmdb-proxy"
SCHEMA = """CREATE TABLE IF NOT EXISTS sakhtv_title (
  type TEXT NOT NULL, id INTEGER NOT NULL, slug TEXT NOT NULL, title TEXT, original_title TEXT,
  year INTEGER, kp_id INTEGER, imdb_id TEXT, seasons INTEGER, hidden INTEGER, has_sources INTEGER,
  kp_rating REAL, imdb_rating REAL, views INTEGER, favorites INTEGER, popularity REAL, likes INTEGER, dislikes INTEGER, like_score INTEGER, agelimits INTEGER, runtime INTEGER, year_end INTEGER, status TEXT, release_date TEXT, scores_at TEXT,
  found_at TEXT, updated_at TEXT, PRIMARY KEY (type, id)
);
CREATE INDEX IF NOT EXISTS sakhtv_title_kp ON sakhtv_title(kp_id);
CREATE INDEX IF NOT EXISTS sakhtv_title_imdb ON sakhtv_title(imdb_id);
"""
COLUMNS = ["type", "id", "slug", "title", "original_title", "year", "kp_id", "imdb_id",
           "seasons", "hidden", "has_sources", "kp_rating", "imdb_rating", "views", "favorites",
           "popularity", "likes", "dislikes", "like_score", "agelimits", "runtime", "year_end", "status",
           "release_date", "scores_at", "found_at", "updated_at"]
ROWS_PER_INSERT = 50
SLUG = re.compile(r"^[0-9a-z][0-9a-z_.-]{0,160}$", re.I)


def pick(row, *keys):
    for key in keys:
        if row.get(key) not in (None, "", 0, "0"):
            return row[key]
    return None


def imdb(value):
    """tt + at least 7 digits: serials give imdb_url / ids without leading zeros."""
    if value is None:
        return None
    match = re.search(r"(?:tt)?(\d{1,10})", str(value))
    return f"tt{int(match.group(1)):07d}" if match and int(match.group(1)) else None


def as_int(value):
    try:
        number = int(str(value).strip())
        return number if number > 0 else None
    except (TypeError, ValueError):
        return None


def flag(value):
    return None if value is None else int(bool(value))


def as_float(value):
    try:
        number = float(str(value).strip())
        return number if number > 0 else None
    except (TypeError, ValueError):
        return None


def as_count(value):
    try:
        return int(float(str(value).strip()))
    except (TypeError, ValueError):
        return None


def scores(r, now):
    """The "scores" object the crawler keeps (detail response's numbers; nested likes accepted)."""
    s = r.get("scores") or {}
    likes = s.get("likes")
    nested = likes if isinstance(likes, dict) else {}
    values = [as_float(s.get("kp_rating")), as_float(s.get("imdb_rating")), as_count(s.get("views")),
              as_count(s.get("favorites", s.get("fav_amount"))), as_float(s.get("popularity")),
              as_count(nested.get("likes") if nested else likes),
              as_count(nested.get("dislikes") if nested else s.get("dislikes")),
              as_count(nested.get("score") if nested else s.get("like_score")),
              as_count(s.get("agelimits")), as_int(s.get("runtime")), as_int(s.get("year_end")),
              s.get("status") or None, s.get("release_date") or None]
    return values + [now if s else None]


def sql(value):
    if value is None:
        return "NULL"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, float):
        return repr(value)
    return "'" + str(value).replace("'", "''") + "'"


def rows(path, now):
    seen = set()
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if not line:
            continue
        r = json.loads(line)
        kind = "serial" if str(r.get("type", "")).startswith("serial") else "movie"
        ident = as_int(r.get("id"))
        slug = pick(r, "slug", "tvshow", "id_alpha")
        if not ident or not slug or not SLUG.match(str(slug)) or (kind, ident) in seen:
            continue
        seen.add((kind, ident))
        yield [kind, ident, str(slug), pick(r, "title", "name", "ru_title"),
               pick(r, "original_title", "ename", "origin_title"), as_int(r.get("year")),
               as_int(pick(r, "kp_id", "kp")), imdb(pick(r, "imdb_id", "imdb_url", "imdb")),
               as_int(r.get("seasons")), flag(r.get("hidden")), flag(r.get("has_sources")),
               *scores(r, now), now, now]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("jsonl")
    parser.add_argument("--out", default="sakhtv.sql")
    parser.add_argument("--execute", action="store_true", help="run on the remote D1 with wrangler")
    args = parser.parse_args()
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    all_rows = list(rows(args.jsonl, now))
    # found_at keeps the first time a title was seen.
    head = f"INSERT INTO sakhtv_title ({', '.join(COLUMNS)}) VALUES "
    tail = (" ON CONFLICT(type, id) DO UPDATE SET " + ", ".join(
        f"{c} = excluded.{c}" for c in COLUMNS if c not in ("type", "id", "found_at")) + ";\n")
    out = pathlib.Path(args.out).resolve()
    with open(out, "w", encoding="utf-8") as f:
        f.write(SCHEMA)
        for i in range(0, len(all_rows), ROWS_PER_INSERT):
            chunk = all_rows[i:i + ROWS_PER_INSERT]
            f.write(head + ", ".join("(" + ", ".join(sql(v) for v in r) + ")" for r in chunk) + tail)
    with_ids = sum(1 for r in all_rows if r[6] or r[7])
    print(f"{len(all_rows)} titles, {with_ids} with kp or imdb -> {out}")
    if args.execute:
        subprocess.run(["npx", "wrangler", "d1", "execute", "kinopub-catalog", "--remote", f"--file={out}"],
                       cwd=WORKER, check=True)


if __name__ == "__main__":
    sys.exit(main())
