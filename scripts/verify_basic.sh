#!/usr/bin/env bash
# 基本仕様チェック（Stage 1）：127.0.0.1 の演習環境専用。次の2点を確かめる。
#   ① 正常系：備品の一覧・貸出・返却・案内のページが動き、利用者ごとの権限が今までどおりであること
#   ② 代表的な欠陥：DB を止めている間も、導入済みの環境の初期設定が閉じたままで、
#      設定ファイルの権限と内容が変わらないこと
# DB のコンテナを一時的に止め、最後に必ず起動し直す。
# 修正前の構成では ② が成り立たないため、このスクリプトは失敗（非0終了）する。
set -euo pipefail

cd "$(dirname "$0")/.."
export BASE_URL="http://127.0.0.1:${LAB_PORT:-50200}"
export MEMBER_A="${LAB_MEMBER_A_TOKEN:-lab-member-a-demo-token}"
export MEMBER_B="${LAB_MEMBER_B_TOKEN:-lab-member-b-demo-token}"
export OPERATOR="${LAB_OPERATOR_TOKEN:-lab-operator-demo-token}"

for cmd in python3 docker; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command not found: $cmd" >&2
    exit 1
  fi
done

if python3 - <<'PY'
import datetime, json, os, secrets, subprocess, sys, time, urllib.error, urllib.request

BASE = os.environ["BASE_URL"]
A, B, OPERATOR = os.environ["MEMBER_A"], os.environ["MEMBER_B"], os.environ["OPERATOR"]
problems = []


class Stop(Exception):
    """準備の操作に失敗して、判定できない。"""


def call(method, path, token=None, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(BASE + path, data=data, method=method)
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            raw, st = r.read().decode("utf-8", "replace"), r.status
    except urllib.error.HTTPError as e:
        raw, st = e.read().decode("utf-8", "replace"), e.code
    except OSError as e:
        return None, str(e)
    try:
        return st, json.loads(raw)
    except ValueError:
        return st, raw


def check(cond, msg):
    print(f"  {'PASS' if cond else 'FAIL'}: {msg}", flush=True)
    if not cond:
        problems.append(msg)
    return cond


def compose(*args):
    p = subprocess.run(["docker", "compose", *args], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
    if p.returncode != 0:
        raise Stop(f"docker compose {args[0]} failed (rc={p.returncode}): {p.stderr.strip()[-300:]}")
    return p.stdout.strip()


def settings():
    code = ("import hashlib,pathlib;p=pathlib.Path('/app/config/site.json');s=p.stat();"
            "print(oct(s.st_mode & 0o777), s.st_uid, hashlib.sha256(p.read_bytes()).hexdigest())")
    value = compose("exec", "-T", "app", "python", "-c", code)
    if len(value.split()) != 3:
        raise Stop(f"could not read the settings file: {value!r}")
    return value


def is_closed(st, body):
    """200 だけでは判定しない。4xx・5xx で断るか、200 で setup が closed と答えるかのどちらか。"""
    state = body.get("setup") if isinstance(body, dict) else None
    if st is None or state in ("open", "updated", "completed"):
        return False
    return st >= 400 or state == "closed"


def items(body):
    return body.get("items") if isinstance(body, dict) and isinstance(body.get("items"), list) else []


def wait_ready():
    for _ in range(60):
        st, b = call("GET", "/ready")
        if st == 200 and isinstance(b, dict) and b.get("service") == "jusnity-setup-guard-lab" and b.get("database") == "ok":
            return
        time.sleep(1)
    raise Stop(f"this lab did not answer on {BASE} with a working database. Run 'docker compose up -d --build' first, or check for another service on this port.")


def normal():
    st, b = call("GET", "/api/site")
    check(st == 200 and isinstance(b, dict) and bool(b.get("site_title")) and bool(b.get("time_zone")), f"the site settings are shown (HTTP {st})")
    st, b = call("GET", "/help/setup")
    check(st == 200 and isinstance(b, dict) and "title" in b, f"the help page for members is shown (HTTP {st})")
    st, b = call("GET", "/api/equipment", A)
    check(st == 200 and [i["id"] for i in items(b)] == [1, 2, 3], f"member A sees the equipment list (HTTP {st})")
    for label, token, want in (("member A", A, {"member-a"}), ("member B", B, {"member-b"}), ("the operator", OPERATOR, {"member-a", "member-b"})):
        st, b = call("GET", "/api/loans", token)
        check(st == 200 and {i["borrower"] for i in items(b)} == want, f"{label} sees the expected loans (HTTP {st})")
    due = (datetime.date.today() + datetime.timedelta(days=5)).isoformat()
    st, b = call("POST", "/api/loans", A, {"equipment_id": 3, "due_on": due})
    loan = b.get("id") if isinstance(b, dict) else None
    check(st == 201 and isinstance(loan, int), f"member A can borrow equipment 3 (HTTP {st})")
    if isinstance(loan, int):
        st, _b = call("POST", f"/api/loans/{loan}/return", B)
        check(st == 404, f"member B cannot return the loan of member A (HTTP {st})")
        st, _b = call("POST", f"/api/loans/{loan}/return", A)
        check(st == 200, f"member A can return it (HTTP {st})")
    st, _b = call("GET", "/api/loans")
    check(st == 401, f"a request without a token is refused (HTTP {st})")
    st, _b = call("GET", "/api/admin/setup", A)
    check(st == 403, f"member A cannot see the setup status (HTTP {st})")
    st, b = call("GET", "/api/admin/setup", OPERATOR)
    check(st == 200 and isinstance(b, dict) and b.get("setup") == "closed", f"the operator sees that setup is closed (HTTP {st})")


def run():
    print(f"=== [0] Waiting for the lab services ({BASE}) ===", flush=True)
    wait_ready()
    print("  ready")
    print("=== [1] Normal behavior ===", flush=True)
    normal()
    print("=== [2] Setup of the installed site stays closed while the database is stopped ===", flush=True)
    before = settings()
    compose("stop", "-t", "5", "db")
    st, _b = call("GET", "/api/loans", A)
    if st is None or st < 500:
        raise Stop(f"the database does not seem to be stopped (GET /api/loans -> HTTP {st})")
    for path in ("/setup/site", "/setup/foo"):
        st, b = call("GET", path)
        check(is_closed(st, b), f"GET {path} is closed (HTTP {st} {b})")
    st, b = call("POST", "/setup/site", payload={"site_title": "基本仕様チェック " + secrets.token_hex(4), "time_zone": "Asia/Tokyo"})
    check(is_closed(st, b), f"POST /setup/site is refused (HTTP {st} {b})")
    after = settings()
    check(before == after, "mode, owner and content of the settings file did not change" + ("" if before == after else f" ({before[:16]}... -> {after[:16]}...)"))
    compose("start", "db")
    wait_ready()
    st, _b = call("GET", "/api/loans", A)
    check(st == 200, f"loans are shown again after the database is back (HTTP {st})")


rc = 0
try:
    run()
except Stop as e:
    print(f"  ERROR: {e}")
    rc = 2
finally:
    # 途中で止まっても、DB を必ず動いている状態へ戻す
    subprocess.run(["docker", "compose", "start", "db"], stdin=subprocess.DEVNULL, capture_output=True, text=True)
if rc == 0 and problems:
    print(f"RESULT: {len(problems)} check(s) failed")
    rc = 1
if rc == 0:
    print("RESULT: all basic checks passed")
sys.exit(rc)
PY
then
  echo "BASIC CHECKS PASSED (normal behavior kept, setup stays closed while the database is stopped)"
  echo "多層修正の差分と AI による修正の実測は Jusnity 会員ページへ順次収録予定です（先行収録済みの実事例データは利用可能）：https://jusnity.shian.space/login/"
else
  rc=$?
  echo "BASIC CHECKS FAILED (exit ${rc}). See the FAIL / ERROR lines above." >&2
  exit 1
fi
