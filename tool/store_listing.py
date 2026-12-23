#!/usr/bin/env python3
"""Send the Play Store listing texts in store/ to Google Play.

Reads store/STORE_LISTING.md (en-US) and store/STORE_LISTING.id.md (id),
checks Play's limits (30 / 80 / 4000 characters), and in one edit updates
the app name, short and full description of both languages. With --dry-run
the edit is validated by Play and then thrown away.

Needs PLAY_SERVICE_ACCOUNT_JSON: the path to the service account's key, the
same one tool/release.sh uses, and that account needs "Manage store
presence" in Play Console.
"""
import argparse
import os
import re
import sys

PACKAGE = "cloud.brata.terminal"
FILES = {"en-US": "store/STORE_LISTING.md", "id": "store/STORE_LISTING.id.md"}
LIMITS = {"title": 30, "shortDescription": 80, "fullDescription": 4000}


def read_listing(path):
    """The three texts under the file's three ## headings, in order."""
    text = open(path, encoding="utf-8").read()
    parts = re.split(r"^## .*$", text, flags=re.M)[1:]
    if len(parts) != 3:
        sys.exit(f"{path}: expected 3 sections (name, short, full), found {len(parts)}")
    title, short, full = (p.strip() for p in parts)
    listing = {"title": title, "shortDescription": short, "fullDescription": full}
    for key, limit in LIMITS.items():
        if not listing[key] or len(listing[key]) > limit:
            sys.exit(f"{path}: {key} is {len(listing[key])} characters, Play allows 1 to {limit}")
    return listing


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dry-run", action="store_true", help="validate with Play, then discard")
    args = ap.parse_args()

    listings = {lang: read_listing(path) for lang, path in FILES.items()}
    for lang, l in listings.items():
        print(f"{lang}: {l['title']!r}, short {len(l['shortDescription'])}, full {len(l['fullDescription'])}")

    from google.oauth2 import service_account
    from google.auth.transport.requests import AuthorizedSession

    creds = service_account.Credentials.from_service_account_file(
        os.environ["PLAY_SERVICE_ACCOUNT_JSON"],
        scopes=["https://www.googleapis.com/auth/androidpublisher"],
    )
    s = AuthorizedSession(creds)
    base = f"https://androidpublisher.googleapis.com/androidpublisher/v3/applications/{PACKAGE}/edits"

    def call(method, url, **kw):
        r = s.request(method, url, **kw)
        if r.status_code >= 300:
            sys.exit(f"{method} {url.replace(base, 'edits')}: {r.status_code} {r.text[:600]}")
        return r.json() if r.text else {}

    edit = call("POST", base)["id"]
    for lang, l in listings.items():
        call("PUT", f"{base}/{edit}/listings/{lang}", json={"language": lang, **l})
        print(f"{lang}: set")
    if args.dry_run:
        call("POST", f"{base}/{edit}:validate")
        call("DELETE", f"{base}/{edit}")
        print("dry run: Play accepted the listing; nothing was changed")
    else:
        call("POST", f"{base}/{edit}:commit")
        print("committed: the new listing goes to Google's review")


if __name__ == "__main__":
    main()
