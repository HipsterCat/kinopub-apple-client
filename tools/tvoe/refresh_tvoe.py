#!/usr/bin/env python3
"""
TVOE cards into D1 (kinopub-catalog): the details the worker's daily sitemap pass does not fetch.

The worker (src/tvoecatalog.js) keeps `tvoe_title` (id, alias, category, name, orig_name, year,
found_at, seen_at, detail_at) and `tvoe_slug` from tvoe.live/sitemap.xml and writes
c2_card.tvoe_alias. This script takes the titles whose card is missing or older than --max-age
days, reads each card from Next data — `tvoe.live/_next/data/{buildId}/p/{alias}.json`, there is
no card-by-id API — and stores it:

  tvoe_title   name, orig_name, year, category, detail_at
  tvoe_detail  id, data (the card without reviews; videos trimmed), fetched_at   (this script's table)

`--seed` first loads every {_id, alias, category} from api.tvoe.live/movies (48 pages of 100), so
the worker does not have to resolve 4 700 slugs one at a time.

tvoe.live answers Russian addresses only, and Qrator bans bursts: one request at a time, a pause
between them, stop at the first 403/429/captcha. Proxies come from TVOE_PROXY
(`http://user:pass@host:port`, several comma-separated, tried in order) or --proxy-file
(proxies.local lines `host:port:user:pass`). Logins are never printed.

Runs anywhere with Python 3.10+ and no packages: GitHub Actions (.github/workflows/tvoe-refresh.yml)
or a Mac:

  CLOUDFLARE_API_TOKEN=… CLOUDFLARE_ACCOUNT_ID=… \
    python3 tools/tvoe/refresh_tvoe.py --proxy-file tools/tvoe/proxies.local --limit 50
"""

import argparse
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

SITE = "https://tvoe.live"
API = "https://api.tvoe.live"
D1_DATABASE_ID = "49b4bd2c-264c-4333-9ae6-20267282247f"  # workers/tmdb-proxy/wrangler.toml
UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/126.0 Safari/537.36")
VIDEO_KEYS = ("_id", "nameForUser", "duration", "thumbnail", "releaseDate", "published",
              "creditsStartTime", "audio")


class Blocked(Exception):
    """403/429/captcha from tvoe: stop the run, try again tomorrow."""


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# ---------------------------------------------------------------- proxies

def proxies_from(args):
    found = [p.strip() for p in os.environ.get("TVOE_PROXY", "").replace("\n", ",").split(",") if p.strip()]
    if args.proxy_file:
        for line in Path(args.proxy_file).read_text().splitlines():
            parts = line.strip().split(":")
            if len(parts) >= 4 and not line.startswith("#"):
                host, port, user, password = parts[:4]
                found.append(f"http://{urllib.parse.quote(user)}:{urllib.parse.quote(password)}@{host}:{port}")
    return found


def redact(proxy):
    url = urllib.parse.urlsplit(proxy)
    return f"{url.scheme}://{url.hostname}:{url.port}"


class Tvoe:
    """GETs through the first proxy that answers; sticks to it while it works."""

    def __init__(self, proxies, pause):
        self.proxies = proxies or [None]
        self.index = 0
        self.pause = pause
        self.last = 0.0
        self.requests = 0

    def opener(self):
        proxy = self.proxies[self.index]
        # urllib sends the login from the proxy URL as Proxy-Authorization on CONNECT.
        handler = urllib.request.ProxyHandler({} if proxy is None else {"http": proxy, "https": proxy})
        return urllib.request.build_opener(handler)

    def get(self, url):
        """(status, bytes). Rotates to the next proxy on a network error; raises Blocked."""
        wait = self.pause - (time.monotonic() - self.last)
        if wait > 0:
            time.sleep(wait)
        errors = []
        for _ in range(len(self.proxies)):
            self.last = time.monotonic()
            self.requests += 1
            request = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "*/*"})
            try:
                with self.opener().open(request, timeout=30) as response:
                    body = response.read()
                    status = response.status
            except urllib.error.HTTPError as error:
                status, body = error.code, error.read()
            except (urllib.error.URLError, TimeoutError, ConnectionError, OSError) as error:
                errors.append(f"{redact(self.proxies[self.index]) if self.proxies[self.index] else 'direct'}: "
                              f"{type(error).__name__}")
                self.index = (self.index + 1) % len(self.proxies)
                continue
            # Every tvoe HTML page loads smartcaptcha.js, so only the status says "blocked".
            if status in (403, 429):
                raise Blocked(f"{status} on {url}")
            return status, body
        raise ConnectionError("every proxy failed: " + "; ".join(errors))


# ---------------------------------------------------------------- D1 (HTTP API)

class D1:
    def __init__(self, account, token, database, dry_run=False):
        self.url = f"https://api.cloudflare.com/client/v4/accounts/{account}/d1/database/{database}/query"
        self.token = token
        self.dry_run = dry_run

    def query(self, sql, params=(), write=False):
        if write and self.dry_run:
            return []
        body = json.dumps({"sql": sql, "params": list(params)}).encode()
        request = urllib.request.Request(self.url, data=body, method="POST", headers={
            "Authorization": f"Bearer {self.token}", "Content-Type": "application/json"})
        for attempt in range(4):
            try:
                with urllib.request.urlopen(request, timeout=60) as response:
                    payload = json.load(response)
                break
            except urllib.error.HTTPError as error:
                text = error.read().decode(errors="replace")[:300]
                if error.code >= 500 and attempt < 3:
                    time.sleep(2 * (attempt + 1))
                    continue
                raise RuntimeError(f"D1 {error.code}: {text}") from None
        if not payload.get("success"):
            raise RuntimeError(f"D1: {payload.get('errors')}")
        return payload["result"][0].get("results", [])


DETAIL_TABLE = """CREATE TABLE IF NOT EXISTS tvoe_detail (
  id TEXT PRIMARY KEY, data TEXT NOT NULL, fetched_at TEXT NOT NULL)"""


# ---------------------------------------------------------------- steps

def build_id(tvoe):
    status, body = tvoe.get(f"{SITE}/filmy")
    match = re.search(rb'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>', body, re.S)
    if status != 200 or not match:
        raise RuntimeError(f"no __NEXT_DATA__ on /filmy ({status})")
    return json.loads(match.group(1))["buildId"]


def seed(tvoe, db):
    """Every {_id, alias, category} from api.tvoe.live/movies into tvoe_title (new rows only)."""
    seen, skip, total = {}, 0, None
    while total is None or skip < total:
        status, body = tvoe.get(f"{API}/movies?limit=100&skip={skip}")
        if status != 200:
            raise RuntimeError(f"/movies skip={skip}: {status}")
        page = json.loads(body)
        total = page["totalSize"]
        for item in page["items"]:
            seen[item["_id"]] = item
        if not page["items"]:
            break
        skip += len(page["items"])
    stamp = now()
    for item in seen.values():
        category = (item.get("category") or {}).get("aliasInUrl")
        db.query(
            "INSERT INTO tvoe_title (id, alias, category, found_at, seen_at) VALUES (?, ?, ?, ?, ?) "
            "ON CONFLICT DO NOTHING", (item["_id"], item["alias"], category, stamp, stamp), write=True)
    print(f"seed: {len(seen)} titles from {API}/movies (totalSize {total})")
    return len(seen)


def queue(db, limit, max_age):
    # Titles on our cards first, then the never-fetched, then the oldest.
    return db.query(
        "SELECT t.id, t.alias FROM tvoe_title t "
        "WHERE t.detail_at IS NULL OR t.detail_at < datetime('now', ?) "
        "ORDER BY EXISTS (SELECT 1 FROM c2_card c WHERE c.tvoe_id = t.id) DESC, "
        "t.detail_at IS NOT NULL, t.detail_at LIMIT ?",
        (f"-{max_age} days", limit))


def trim(data):
    data = dict(data)
    reviews = data.pop("reviews", None) or {}
    data["reviewsCount"] = reviews.get("totalSize")
    videos = data.get("videos") or {}
    slim = lambda v: {k: v.get(k) for k in VIDEO_KEYS if k in v}
    data["videos"] = {
        "trailers": [slim(v) for v in videos.get("trailers") or []],
        "seasons": [[slim(v) for v in season] for season in videos.get("seasons") or []],
        **({"movie": slim(videos["movie"])} if isinstance(videos.get("movie"), dict) else {}),
    }
    return data


def fetch_details(tvoe, db, rows):
    build, done, gone = build_id(tvoe), 0, 0
    for row in rows:
        url = f"{SITE}/_next/data/{build}/p/{urllib.parse.quote(row['alias'])}.json"
        status, body = tvoe.get(url)
        if status == 404 and not body.startswith(b"{"):
            build = build_id(tvoe)  # a new deploy rotated buildId mid-run
            status, body = tvoe.get(url.replace(url.split("/")[5], build))
        stamp = now()
        if status == 404:
            db.query("UPDATE tvoe_title SET detail_at = ? WHERE id = ?", (stamp, row["id"]), write=True)
            gone += 1
            continue
        if status != 200:
            print(f"  {row['alias']}: {status}, skipped")
            continue
        data = (json.loads(body).get("pageProps") or {}).get("data") or {}
        if data.get("_id") != row["id"]:
            print(f"  {row['alias']}: id {data.get('_id')} ≠ {row['id']}, skipped")
            continue
        year = (data.get("dateReleased") or "")[:4]
        db.query("UPDATE tvoe_title SET name = ?, orig_name = ?, year = ?, category = ?, detail_at = ? "
                 "WHERE id = ?",
                 (data.get("name"), data.get("origName"), int(year) if year.isdigit() else None,
                  data.get("categoryAlias"), stamp, row["id"]), write=True)
        db.query("INSERT OR REPLACE INTO tvoe_detail (id, data, fetched_at) VALUES (?, ?, ?)",
                 (row["id"], json.dumps(trim(data), ensure_ascii=False, separators=(",", ":")), stamp),
                 write=True)
        done += 1
    return done, gone


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--seed", action="store_true", help="load every id/alias from api.tvoe.live/movies first")
    parser.add_argument("--limit", type=int, default=int(os.environ.get("TVOE_LIMIT", "300")),
                        help="cards per run (default 300)")
    parser.add_argument("--max-age", type=int, default=30, help="refetch cards older than N days")
    parser.add_argument("--pause", type=float, default=1.5, help="seconds between requests")
    parser.add_argument("--proxy-file", help="proxies.local (host:port:user:pass lines)")
    parser.add_argument("--dry-run", action="store_true", help="read D1, fetch, write nothing")
    args = parser.parse_args()

    account, token = os.environ.get("CLOUDFLARE_ACCOUNT_ID"), os.environ.get("CLOUDFLARE_API_TOKEN")
    if not account or not token:
        sys.exit("CLOUDFLARE_ACCOUNT_ID and CLOUDFLARE_API_TOKEN are required")
    db = D1(account, token, os.environ.get("D1_DATABASE_ID", D1_DATABASE_ID), args.dry_run)
    proxies = proxies_from(args)
    tvoe = Tvoe(proxies, args.pause)
    print(f"proxies: {', '.join(redact(p) for p in proxies) or 'none (direct)'}")

    if not db.query("SELECT name FROM sqlite_master WHERE type='table' AND name='tvoe_title'"):
        sys.exit("tvoe_title does not exist yet: the worker creates it (src/tvoecatalog.js)")
    db.query(DETAIL_TABLE, write=True)

    try:
        if args.seed:
            seed(tvoe, db)
        rows = queue(db, args.limit, args.max_age)
        print(f"queue: {len(rows)} cards")
        done, gone = fetch_details(tvoe, db, rows) if rows else (0, 0)
        print(f"cards: {done} stored, {gone} gone (404), {tvoe.requests} requests")
    except Blocked as error:
        print(f"::warning::tvoe blocked us: {error}. Stopped; the next run continues.")
    stats = db.query(
        "SELECT (SELECT COUNT(*) FROM tvoe_title) titles, "
        "(SELECT COUNT(*) FROM tvoe_title WHERE detail_at IS NOT NULL) with_card, "
        "(SELECT COUNT(*) FROM c2_card WHERE tvoe_id IS NOT NULL) linked, "
        "(SELECT COUNT(*) FROM c2_card WHERE tvoe_alias IS NOT NULL) with_alias")
    print("d1:", json.dumps(stats[0] if stats else {}))


if __name__ == "__main__":
    main()
