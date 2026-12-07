#!/usr/bin/env python3
"""Download TestFlight crash feedback (comment + crash log) via the App Store Connect API."""
import base64, json, os, sys, time, urllib.request, urllib.parse
import jwt

BUNDLE_ID = "com.soda.kinopub"
raw = os.environ["APP_STORE_CONNECT_API_KEY_CONTENT"]
key = raw if "BEGIN" in raw else base64.b64decode("".join(raw.split())).decode()
token = jwt.encode(
    {"iss": os.environ["APP_STORE_CONNECT_ISSUER_ID"], "iat": int(time.time()),
     "exp": int(time.time()) + 1100, "aud": "appstoreconnect-v1"},
    key, algorithm="ES256",
    headers={"kid": os.environ["APP_STORE_CONNECT_API_KEY_ID"], "typ": "JWT"})

def get(path, params=None):
    url = path if path.startswith("http") else "https://api.appstoreconnect.apple.com" + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + token})
    try:
        with urllib.request.urlopen(req) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        print("HTTP", e.code, url, e.read()[:500], file=sys.stderr)
        return None

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
app = get("/v1/apps", {"filter[bundleId]": BUNDLE_ID})["data"][0]["id"]
subs = get(f"/v1/apps/{app}/betaFeedbackCrashSubmissions", {"limit": 30, "sort": "-createdDate", "include": "build"})
json.dump(subs, open(f"{out}/submissions.json", "w"), indent=1)
for s in (subs or {}).get("data", []):
    log = get(f"/v1/betaFeedbackCrashSubmissions/{s['id']}/crashLog")
    if log:
        json.dump(log, open(f"{out}/{s['id']}.json", "w"), indent=1)
        text = log.get("data", {}).get("attributes", {}).get("logText")
        if text:
            open(f"{out}/{s['id']}.crash", "w").write(text)
print("submissions:", len((subs or {}).get("data", [])))
