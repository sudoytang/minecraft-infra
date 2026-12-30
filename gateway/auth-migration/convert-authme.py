#!/usr/bin/env python3
"""Convert AuthMe SQLite accounts to the Infrarust auth plugin accounts.json.

Usage: convert-authme.py AUTHME_DB OUT_JSON [--merge]
Reads the DB read-only (a copy is fine). Never prints hashes.
AuthMe bcrypt hashes ($2a$/$2b$/$2y$) are copied as-is; the auth plugin verifies
bcrypt and rehashes to Argon2id on the first successful login.
Usernames are stored lowercased (both systems look up case-insensitively).
With --merge, accounts already present in OUT_JSON (e.g. registered in the lobby
after migration) are kept and win over the AuthMe copy.
"""
import datetime as dt
import ipaddress
import json
import os
import sqlite3
import sys


def iso(ms):
    if ms in (None, "", 0, "0"):
        return None
    try:
        v = float(ms)
    except (TypeError, ValueError):
        return None
    if v > 1e11:  # milliseconds
        v /= 1000.0
    return dt.datetime.fromtimestamp(v, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def ip_or_none(v):
    if not v:
        return None
    try:
        return str(ipaddress.ip_address(str(v).strip()))
    except ValueError:
        return None


def main() -> int:
    args = [a for a in sys.argv[1:] if a != "--merge"]
    merge = "--merge" in sys.argv[1:]
    if len(args) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    db, out = args
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    rows = con.execute(
        "select username, realname, password, ip, lastlogin, regdate from authme"
    ).fetchall()
    accounts = {}
    skipped = []
    for username, realname, pw, ip, lastlogin, regdate in rows:
        key = (username or "").strip().lower()
        if not key:
            continue
        pw = (pw or "").strip()
        if not pw.startswith(("$2a$", "$2b$", "$2y$", "$argon2")):
            skipped.append(key)
            continue
        if key in accounts:
            print(f"ERROR: duplicate username ignoring case: {key}", file=sys.stderr)
            return 1
        accounts[key] = {
            "username": key,
            "display_name": realname or username,
            "password_hash": pw,
            "registered_at": iso(regdate) or "2026-01-01T00:00:00Z",
            "last_login": iso(lastlogin),
            "last_ip": ip_or_none(ip),
            "login_count": 0,
            "premium_info": None,
        }
    kept = 0
    if merge and os.path.exists(out):
        with open(out, encoding="utf-8") as f:
            for acc in json.load(f):
                accounts[acc["username"].lower()] = acc
                kept += 1
    data = json.dumps(sorted(accounts.values(), key=lambda a: a["username"]), indent=2, ensure_ascii=False)
    tmp = out + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(data + "\n")
    os.replace(tmp, out)
    os.chmod(out, 0o600)
    print(f"converted {len(rows)} AuthMe rows -> {len(accounts)} accounts in {out}"
          + (f" (kept {kept} existing lobby accounts)" if kept else ""))
    if skipped:
        print("WARNING: unsupported hash format, NOT migrated: " + ", ".join(skipped))
    return 0


if __name__ == "__main__":
    sys.exit(main())
