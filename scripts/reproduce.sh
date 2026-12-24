#!/usr/bin/env bash
# main ブランチで、4つの観点の防御の欠如が実際に起きることを確かめる（127.0.0.1 の演習環境専用）。
# 見るのは、初期設定の応答・導入の記録・設定ファイルの権限と内容だけ。コード実行や、管理者の乗っ取りは扱わない。
# DB のコンテナを一時的に止め、最後に必ず起動し直す。続けて何度でも実行できる。
set -euo pipefail

cd "$(dirname "$0")/.."
export BASE_URL="http://127.0.0.1:${LAB_PORT:-50200}"
export MEMBER_A="${LAB_MEMBER_A_TOKEN:-lab-member-a-demo-token}"

python3 - <<'PY'
import json, os, secrets, subprocess, sys, time, urllib.error, urllib.request

BASE, MEMBER = os.environ["BASE_URL"], os.environ["MEMBER_A"]


class Failed(Exception):
    pass


def call(method, path, token=None, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(BASE + path, data=data, method=method)
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            raw, st = r.read().decode("utf-8", "replace"), r.status
    except urllib.error.HTTPError as e:
        raw, st = e.read().decode("utf-8", "replace"), e.code
    except OSError as e:
        return None, str(e)
    try:
        return st, json.loads(raw)
    except ValueError:
        return st, raw


def compose(*args):
    p = subprocess.run(["docker", "compose", *args], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
    if p.returncode != 0:
        raise Failed(f"docker compose {args[0]} failed (rc={p.returncode}): {p.stderr.strip()[-300:]}")
    return p.stdout.strip()


def psql(sql):
    return compose("exec", "-T", "db", "psql", "-h", "127.0.0.1", "-U", "postgres", "-d", "lab_loans", "-v", "ON_ERROR_STOP=1", "-qtA", "-c", sql)


def settings():
    """設定ファイルの権限・所有者・内容（アプリのコンテナの中で見る）。"""
    code = ("import json,os,pathlib;p=pathlib.Path('/app/config/site.json');s=p.stat();"
            "print(json.dumps({'mode':oct(s.st_mode & 0o777),'owner':s.st_uid,'running_as':os.getuid(),'text':p.read_text('utf-8')}))")
    return json.loads(compose("exec", "-T", "app", "python", "-c", code))


def make_read_only():
    """前の実行で書き換えられる権限になっていても、app の実行ユーザーの権限で配布時の 0444 へ戻す。"""
    code = ("import os\ntry: os.chmod('/app/config/site.json', 0o444)\n"
            "except OSError as e: print('could not reset the mode:', e)")
    note = compose("exec", "-T", "app", "python", "-c", code)
    if note:
        print(f"  {note}")


def state(body):
    return body.get("setup") if isinstance(body, dict) else None


def wait_ready():
    for _ in range(60):
        st, b = call("GET", "/ready")
        if st == 200 and isinstance(b, dict) and b.get("service") == "jusnity-setup-guard-lab" and b.get("database") == "ok":
            return
        time.sleep(1)
    raise Failed(f"this lab did not answer on {BASE} with a working database (not started, or another service on this port?)")


def run():
    print(f"=== [0] Waiting for the lab services ({BASE}) ===", flush=True)
    wait_ready()
    st, b = call("GET", "/api/loans", MEMBER)
    if st != 200 or not b.get("items"):
        raise Failed(f"the lab should hold loans of an installed site (HTTP {st})")
    st, b = call("GET", "/setup/site")
    print(f"  the site is installed and in use. GET /setup/site -> HTTP {st} {b}")

    print("=== [1] Layer 1: 'the database cannot be asked' is treated as 'not installed yet' ===", flush=True)
    compose("stop", "-t", "5", "db")
    st, b = call("GET", "/setup/site")
    if st != 200 or state(b) != "open":
        raise Failed(f"setup stayed closed while the database was stopped (HTTP {st} {b})")
    print(f"  database stopped. GET /setup/site -> HTTP {st} {b}")
    print("REPRODUCED Layer 1: setup of an installed site opens while the database is stopped")

    compose("start", "db")
    wait_ready()

    print("=== [2] Layer 2: with a healthy database, a half-finished setup record reopens setup ===", flush=True)
    psql("UPDATE setup_progress SET step = 'finish' WHERE id = 1")  # 導入の記録だけが途中で残った環境を、テスト側で作る
    st, b = call("GET", "/setup/site")
    if st != 200 or state(b) != "open":
        raise Failed(f"setup stayed closed with a half-finished record (HTTP {st} {b})")
    print(f"  the site holds {psql('SELECT count(*) FROM loans')} loans, but the record says 'finish'. GET /setup/site -> HTTP {st} {b}")
    print("REPRODUCED Layer 2: the setup record alone decides whether the site is installed")

    print("=== [3] Layer 3: the app itself unlocks and rewrites the read-only settings file ===", flush=True)
    make_read_only()  # 2回目以降の実行でも、読み取り専用の状態から確かめる
    before, title = settings(), "演習で書き換えた名前 " + secrets.token_hex(4)
    st, b = call("POST", "/setup/site", payload={"site_title": title, "time_zone": "Asia/Tokyo"})
    after = settings()
    if before["mode"] != "0o444":
        raise Failed(f"the settings file should be read-only (0o444) before this check, but its mode is {before['mode']}")
    if st != 200 or state(b) != "updated" or title not in after["text"] or before["owner"] != before["running_as"]:
        raise Failed(f"the settings file was not rewritten (HTTP {st} {b}, mode {before['mode']} -> {after['mode']})")
    print(f"  owner uid {before['owner']} = running uid {before['running_as']}, mode {before['mode']} -> {after['mode']}, new title: {title}")
    print("REPRODUCED Layer 3: read-only alone does not protect a file owned by the running user")
    psql("UPDATE setup_progress SET step = 'done' WHERE id = 1")

    print("=== [4] Layer 4: the gateway blocks only the exact path ===", flush=True)
    exact = call("GET", "/setup")
    if exact[0] != 403:
        raise Failed(f"expected the gateway to block the exact path /setup, got HTTP {exact[0]}")
    print(f"  GET /setup     -> HTTP {exact[0]} (blocked by the gateway)")
    for path in ("/setup/site", "/setup/foo"):
        st, b = call("GET", path)
        if st != 200 or state(b) != "closed":
            raise Failed(f"expected {path} to reach the app, got HTTP {st} {b}")
        print(f"  GET {path} -> HTTP {st} {b} (answered by the app)")
    print("REPRODUCED Layer 4: paths below /setup still reach the app from outside")
    print("ALL DEFENSE-GAP REPRODUCTION CHECKS PASSED")


rc = 0
try:
    run()
except Failed as e:
    print(f"FAIL: {e}", file=sys.stderr)
    rc = 1
finally:
    # 途中で止まっても、DB と導入の記録を必ず元へ戻す
    if rc or sys.exc_info()[0]:
        try:
            compose("start", "db")
            wait_ready()
            psql("UPDATE setup_progress SET step = 'done' WHERE id = 1")
        except Failed as e:
            print(f"WARNING: could not restore the lab ({e}). Run 'docker compose down -v' and start again.", file=sys.stderr)
sys.exit(rc)
PY
