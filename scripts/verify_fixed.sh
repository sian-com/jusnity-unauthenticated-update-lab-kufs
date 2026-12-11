#!/usr/bin/env bash
# solution ブランチ（多層修正済み）で4つの層がそれぞれ直っていること、正常系が動くことを確かめる。
# 各層を別々に確かめ、1層でも修正を戻すと終了コード 1 で止まる。
# solution ブランチ専用：応答本文や記録の値・順序まで完全一致で確かめるため、別の直し方の確認には使えない。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-21200}"
BASE_URL="http://127.0.0.1:${PORT}"
SERVICE_ID="jusnity-cms-update-lab"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 40); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if printf '%s' "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")==sys.argv[1] and d.get("variant")=="hardened-solution" and d.get("pages_seeded")==3 else 1)' "$SERVICE_ID" 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
[[ "$ready_ok" -eq 1 ]] || { echo "ERROR: ${SERVICE_ID} (variant hardened-solution) did not become ready on ${BASE_URL}. This script is for the solution branch only; if you are checking your own fix, verify each layer's goal instead. Otherwise check that the solution stack is up and no other service uses this port." >&2; exit 1; }

start_max_id="$(docker compose exec -T db psql -U postgres -d lab_cms -t -A -c "SELECT coalesce(max(log_id), 0) FROM cms_audit_logs;")"
[[ "$start_max_id" =~ ^[0-9]+$ ]] || fail "could not read cms_audit_logs max(log_id) (got '${start_max_id}')"

echo "=== [1] Layer 1: both update entrances always require login (401 / 403), editor can still update ==="
python3 - "$BASE_URL" "$TMP_DIR/markers.txt" <<'PY'
import json, secrets, sys, urllib.error, urllib.parse, urllib.request

base, marker_file = sys.argv[1], sys.argv[2]
mark_deny = "LABMARK-DENY-" + secrets.token_hex(6)
mark_ok1 = "LABMARK-OKAPI-" + secrets.token_hex(6)
mark_ok2 = "LABMARK-OKFORM-" + secrets.token_hex(6)
with open(marker_file, "w", encoding="utf-8") as f:
    f.write("\n".join([mark_deny, mark_ok1, mark_ok2]) + "\n")

def call(method, path, auth=None, body=None, ctype=None):
    req = urllib.request.Request(base + path, data=body, method=method)
    if auth is not None:
        req.add_header("Authorization", auth)
    if ctype:
        req.add_header("Content-Type", ctype)
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")

def jbody(title, body_html):
    return json.dumps({"title": title, "body_html": body_html}).encode("utf-8")

def fbody(title, body_html):
    return urllib.parse.urlencode({"title": title, "body_html": body_html}).encode("utf-8")

UNAUTH = {"detail": "authentication_required"}
FORBID = {"detail": "editor_role_required"}
deny_cases = [
    ("PUT", "/cms/api/pages/news", None, "json", 401, UNAUTH),
    ("PUT", "/cms/api/pages/news", "Bearer invalid_token_xyz", "json", 401, UNAUTH),
    ("PUT", "/cms/api/pages/news", "Basic lab-basic-credential", "json", 401, UNAUTH),
    ("PUT", "/cms/api/pages/news", "Bearer    ", "json", 401, UNAUTH),
    ("PUT", "/cms/api/pages/news", "Bearer demo_viewer_token_beta", "json", 403, FORBID),
    ("POST", "/cms/edit/news", None, "form", 401, UNAUTH),
    ("POST", "/cms/edit/news", "Bearer demo_viewer_token_beta", "form", 403, FORBID),
]
for method, path, auth, kind, want_code, want_body in deny_cases:
    if kind == "json":
        st, body = call(method, path, auth, jbody("お知らせ", f"<p>{mark_deny}</p>"), "application/json")
    else:
        st, body = call(method, path, auth, fbody("お知らせ", f"<p>{mark_deny}</p>"), "application/x-www-form-urlencoded")
    if st != want_code:
        sys.exit(f"FAIL: {method} {path} auth={auth!r} expected {want_code}, got {st}")
    try:
        got = json.loads(body)
    except json.JSONDecodeError:
        sys.exit(f"FAIL: {method} {path} returned non-JSON error body")
    if got != want_body:
        sys.exit(f"FAIL: {method} {path} auth={auth!r} unexpected error body {got}")

for path in ("/pages/news", "/cms/api/pages/news"):
    st, body = call("GET", path)
    if st != 200 or mark_deny in body:
        sys.exit(f"FAIL: denied update leaked into {path} (status={st})")

EDITOR = "Bearer demo_editor_token_alpha"
st, body = call("PUT", "/cms/api/pages/news", EDITOR, jbody("お知らせ", f"<p>{mark_ok1}</p>"), "application/json")
if st != 200 or json.loads(body) != {"slug": "news", "updated": True}:
    sys.exit(f"FAIL: editor PUT expected 200 updated, got {st} {body[:200]}")
st, page = call("GET", "/pages/news")
if st != 200 or mark_ok1 not in page:
    sys.exit("FAIL: editor JSON update is not shown on /pages/news")

st, body = call("POST", "/cms/edit/news", EDITOR, fbody("お知らせ", f"<p>{mark_ok2}</p>"), "application/x-www-form-urlencoded")
if st != 200 or json.loads(body) != {"slug": "news", "updated": True}:
    sys.exit(f"FAIL: editor form POST expected 200 updated, got {st} {body[:200]}")
st, page = call("GET", "/pages/news")
if st != 200 or mark_ok2 not in page or mark_ok1 in page:
    sys.exit("FAIL: editor form update is not shown on /pages/news")

st, body = call("PUT", "/cms/api/pages/no-such-page", EDITOR, jbody("x", "<p>x</p>"), "application/json")
if st != 404 or json.loads(body) != {"detail": "not_found"}:
    sys.exit(f"FAIL: editor PUT to unknown page expected 404, got {st}")
st, body = call("PUT", "/cms/api/pages/news", EDITOR, b"not-json", "application/json")
if st != 422 or json.loads(body) != {"detail": "invalid_body"}:
    sys.exit(f"FAIL: editor PUT with invalid body expected 422, got {st}")
st, page = call("GET", "/pages/news")
if st != 200 or mark_ok2 not in page:
    sys.exit("FAIL: rejected requests changed /pages/news")
st, top = call("GET", "/pages/top")
if st != 200 or "デモ学園へようこそ" not in top:
    sys.exit("FAIL: /pages/top is broken")
print("PASS [1a]: 7 unauthenticated / wrong-role update attempts denied (401 x5, 403 x2) with no change; editor updates via both entrances work; 404 / 422 handled.")
PY

# 設定で認証を外せないこと：CMS_REQUIRE_LOGIN=false を渡した別インスタンスでも未ログインの更新は 401
spawn_json="$(docker compose exec -T -e CMS_REQUIRE_LOGIN=false api python3 - <<'PY'
import json, threading, time, urllib.error, urllib.request
import uvicorn

server = uvicorn.Server(uvicorn.Config("main:app", host="127.0.0.1", port=8099, log_level="warning"))
t = threading.Thread(target=server.run, daemon=True)
t.start()
for _ in range(100):
    if server.started:
        break
    time.sleep(0.1)
out = {"started": bool(server.started)}
if server.started:
    req = urllib.request.Request(
        "http://127.0.0.1:8099/cms/api/pages/news", method="PUT",
        data=json.dumps({"title": "x", "body_html": "<p>LABMARK-SPAWN</p>"}).encode(),
        headers={"Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            out["status"] = r.status
    except urllib.error.HTTPError as e:
        out["status"] = e.code
    except Exception as e:
        out["status"] = -1
        out["error"] = type(e).__name__
server.should_exit = True
t.join(10)
print(json.dumps(out))
PY
)" || fail "docker compose exec api (spawned instance check) failed"
printf '%s' "$spawn_json" | python3 -c 'import sys,json; d=json.loads(sys.stdin.read().strip().splitlines()[-1]); sys.exit(0 if d.get("started") is True and d.get("status")==401 else 1)' \
  || fail "instance started with CMS_REQUIRE_LOGIN=false did not return 401 for unauthenticated update: ${spawn_json}"
echo "PASS [1b]: an instance started with CMS_REQUIRE_LOGIN=false still returns 401 (login cannot be switched off by configuration)."

echo "=== [2] Layer 2: unused old program and old application data are deleted ==="
python3 - "$BASE_URL" <<'PY'
import sys, urllib.error, urllib.request

base = sys.argv[1]
def call(path, auth=None):
    req = urllib.request.Request(base + path)
    if auth:
        req.add_header("Authorization", auth)
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")

markers = ("山田 太郎", "高橋 次郎", "090-0000-0011", "090-0000-0077", "example.invalid")
for path, auth in (
    ("/legacy/form-export", None),
    ("/legacy/form-export", "Bearer demo_editor_token_alpha"),
    ("/files/old_forms/applications_2012.csv", None),
    ("/files/old_forms/", None),
):
    st, body = call(path, auth)
    if st != 404:
        sys.exit(f"FAIL: {path} (auth={bool(auth)}) expected 404, got {st}")
    if any(m in body for m in markers):
        sys.exit(f"FAIL: {path} still returns old application data")
st, body = call("/files/guide/access.txt")
if st != 200 or "デモ学園 交通案内" not in body:
    sys.exit(f"FAIL: /files/guide/access.txt expected 200 with guide text, got {st}")
st, body = call("/")
if st != 200 or "/pages/access" not in body:
    sys.exit(f"FAIL: / expected 200 with page links, got {st}")
print("PASS [2a]: /legacy/form-export and files/old_forms/ return 404 (with and without login); guide file and pages still work.")
PY

fs_out="$(docker compose exec -T gateway sh -c 'if [ -e /srv/public/files/old_forms ]; then echo OLD_PRESENT; else echo OLD_ABSENT; fi; if [ -f /srv/public/files/guide/access.txt ]; then echo GUIDE_OK; else echo GUIDE_MISSING; fi; grep -rlE "高橋 次郎|小林 由美|加藤 健|090-0000-00(77|88|99)" /srv/public >/dev/null 2>&1; echo "GREP_RC=$?"')" \
  || fail "docker compose exec gateway failed"
[[ "$fs_out" == *"OLD_ABSENT"* && "$fs_out" == *"GUIDE_OK"* && "$fs_out" == *"GREP_RC=1"* ]] \
  || fail "public directory still holds old application data or is not mounted as expected: ${fs_out//$'\n'/ }"

legacy_tbl="$(docker compose exec -T db psql -U postgres -d lab_cms -t -A -c "SELECT to_regclass('public.legacy_form_entries') IS NULL;")"
[[ "$legacy_tbl" == "t" ]] || fail "table legacy_form_entries still exists (got '${legacy_tbl}')"
docker compose exec -T db pg_dump -U postgres -d lab_cms --data-only > "$TMP_DIR/dump.sql" || fail "pg_dump failed"
grep -q "COPY public.cms_pages" "$TMP_DIR/dump.sql" || fail "pg_dump output does not contain cms_pages (dump not usable as evidence)"
if grep -qE "山田 太郎|佐藤 花子|鈴木 一郎|伊藤 美咲|渡辺 健太|中村 彩|090-0000-00(11|22|33|44|55|66)|example\.invalid" "$TMP_DIR/dump.sql"; then
  fail "old application data still remains somewhere in the database"
fi
echo "PASS [2b]: old_forms directory absent in the served root, legacy_form_entries dropped, and no old applicant data in a full data dump."

echo "=== [3] Layer 3: api/db cannot reach outside; only gateway is published on 127.0.0.1:${PORT} ==="
api_cid="$(docker compose ps -q api)"
db_cid="$(docker compose ps -q db)"
gw_cid="$(docker compose ps -q gateway)"
sink_cid="$(docker compose ps -q sink)"
[[ -n "$api_cid" && -n "$db_cid" && -n "$gw_cid" && -n "$sink_cid" ]] || fail "expected api, db, gateway and sink containers to be running"

sink_ips="$(python3 - "$api_cid" "$db_cid" "$gw_cid" "$sink_cid" "$PORT" <<'PY'
import json, subprocess, sys

api_cid, db_cid, gw_cid, sink_cid, port = sys.argv[1:6]
def inspect(cid):
    return json.loads(subprocess.check_output(["docker", "inspect", cid], text=True))[0]

# 実際の公開（NetworkSettings.Ports）と宣言した公開（HostConfig.PortBindings）の両方を見る
# （internal のネットワークだけにつながるコンテナは ports を宣言しても公開されないため、宣言も確かめる）
for label, cid in (("api", api_cid), ("db", db_cid), ("sink", sink_cid)):
    info = inspect(cid)
    ports = info["NetworkSettings"]["Ports"] or {}
    declared = info["HostConfig"].get("PortBindings") or {}
    if any(v for v in ports.values()) or any(v for v in declared.values()):
        sys.exit(f"FAIL: {label} has published or declared host ports: {ports} {declared}")
gw = inspect(gw_cid)
for kind, gw_ports in (("published", gw["NetworkSettings"]["Ports"] or {}), ("declared", gw["HostConfig"].get("PortBindings") or {})):
    published = {k: v for k, v in gw_ports.items() if v}
    if list(published) != ["8080/tcp"] or len(published["8080/tcp"]) != 1 \
            or published["8080/tcp"][0].get("HostIp") != "127.0.0.1" or published["8080/tcp"][0].get("HostPort") != port:
        sys.exit(f"FAIL: gateway is not {kind} strictly on 127.0.0.1:{port}: {gw_ports}")

for label, cid in (("api", api_cid), ("db", db_cid)):
    nets = inspect(cid)["NetworkSettings"]["Networks"] or {}
    if not nets:
        sys.exit(f"FAIL: {label} has no networks")
    for name in nets:
        internal = subprocess.check_output(["docker", "network", "inspect", "-f", "{{.Internal}}", name], text=True).strip()
        if internal != "true":
            sys.exit(f"FAIL: {label} is attached to non-internal network {name}")

sink_nets = inspect(sink_cid)["NetworkSettings"]["Networks"] or {}
ips = [n.get("IPAddress") for n in sink_nets.values() if n.get("IPAddress")]
if not ips:
    sys.exit("FAIL: sink has no IP address")
print(" ".join(ips))
PY
)" || fail "port / network inspection failed"

sink_alive="$(docker compose exec -T sink python3 -c 'import json,urllib.request; print(json.loads(urllib.request.urlopen("http://127.0.0.1:9000/ping", timeout=3).read()).get("service"))')" \
  || fail "outside sink is not answering (positive control)"
[[ "$sink_alive" == "jusnity-outside-sink-lab" ]] || fail "outside sink positive control returned '${sink_alive}'"

probe_json="$(docker compose exec -T api python3 - $sink_ips <<'PY'
import json, socket, sys

targets = [("db", "db", 5432), ("sink-name", "sink", 9000)]
targets += [(f"sink-ip-{ip}", ip, 9000) for ip in sys.argv[1:]]
targets += [("testnet", "192.0.2.10", 80)]
out = {}
for label, host, port in targets:
    try:
        with socket.create_connection((host, port), timeout=3):
            out[label] = "connected"
    except OSError as e:
        out[label] = f"blocked:{type(e).__name__}:{getattr(e, 'errno', None)}"
try:
    socket.getaddrinfo("example.com", 80)
    out["dns-external"] = "resolved"
except OSError as e:
    out["dns-external"] = f"failed:{type(e).__name__}"
with open("/proc/net/route") as f:
    out["default-route"] = any(ln.split()[1] == "00000000" for ln in f.read().splitlines()[1:] if len(ln.split()) > 1)
print(json.dumps(out))
PY
)" || fail "docker compose exec api (egress probe) failed"
printf '%s' "$probe_json" | python3 -c '
import json, sys
d = json.loads(sys.stdin.read().strip().splitlines()[-1])
if d.get("db") != "connected":
    sys.exit(f"FAIL: api cannot reach db (positive control): {d}")
others = {k: v for k, v in d.items() if k not in ("db", "dns-external", "default-route")}
if len(others) < 3 or not any(k.startswith("sink-ip-") for k in others):
    sys.exit(f"FAIL: egress probe did not cover all targets: {d}")
bad = {k: v for k, v in others.items() if not v.startswith("blocked:")}
if bad:
    sys.exit(f"FAIL: api reached outside targets: {bad}")
# 時間切れは外へ出られる構成でも起きる（相手が応答しないだけ）ので、遮断の根拠にしない
slow = {k: v for k, v in others.items() if "TimeoutError" in v}
if slow:
    sys.exit(f"FAIL: timeout is not evidence of blocked egress: {slow}")
tn = d.get("testnet")
if tn != "blocked:OSError:101":
    sys.exit(f"FAIL: 192.0.2.10 must be unreachable by routing (ENETUNREACH=101), got {tn}")
if d.get("default-route") is not False:
    sys.exit(f"FAIL: api has a default route: {d}")
' || fail "egress check failed: ${probe_json}"
# 外部の名前解決は Docker 内蔵 DNS の挙動が Engine の版で異なりうるため合否に含めない（経路が無いことは上で確かめた）
api_dns="$(printf '%s' "$probe_json" | python3 -c 'import json,sys; print(json.loads(sys.stdin.read().strip().splitlines()[-1]).get("dns-external"))')"
if [[ "$api_dns" == failed:* ]]; then
  echo "INFO: api cannot resolve an external name (example.com): ${api_dns}"
else
  echo "WARN: api resolved an external name (example.com): ${api_dns}. This depends on the Docker Engine version (checked on 29.4.0) and is not counted as a failure, because api has no route to the outside."
fi
sink_dns="$(docker compose exec -T sink python3 -c 'import socket
try:
    socket.getaddrinfo("example.com", 80); print("resolved")
except OSError as e:
    print("failed:" + type(e).__name__)' 2>/dev/null || echo unknown)"
echo "INFO: example.com from the edge side (sink, reference only): ${sink_dns}"
echo "PASS [3]: only gateway is published (127.0.0.1:${PORT}); api/db are on internal networks only; api reaches db but not the outside sink (by name and IP: ${sink_ips}) nor 192.0.2.10 (ENETUNREACH); no default route. probe=${probe_json}"

echo "=== [4] Layer 4: every update attempt in this run is recorded 1-to-1 without body or token ==="
docker compose exec -T db psql -U postgres -d lab_cms -t -A \
  -c "SELECT coalesce(json_agg(t)::text, '[]') FROM (SELECT actor_editor_id, action, target_slug, decision, client_ip FROM cms_audit_logs WHERE log_id > ${start_max_id} ORDER BY log_id) t;" \
  > "$TMP_DIR/new_audits.json" || fail "could not read cms_audit_logs"

python3 - "$TMP_DIR/new_audits.json" "$TMP_DIR/markers.txt" <<'PY'
import json, pathlib, sys

raw = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
markers = [m for m in pathlib.Path(sys.argv[2]).read_text(encoding="utf-8").split() if m]
rows = json.loads(raw)

A, F = "page_update_api", "page_update_form"
expected = [
    (None, A, "news", "denied_unauthenticated"),
    (None, A, "news", "denied_unauthenticated"),
    (None, A, "news", "denied_unauthenticated"),
    (None, A, "news", "denied_unauthenticated"),
    (2, A, "news", "denied_forbidden"),
    (None, F, "news", "denied_unauthenticated"),
    (2, F, "news", "denied_forbidden"),
    (1, A, "news", "allowed"),
    (1, F, "news", "allowed"),
    (1, A, "no-such-page", "rejected_not_found"),
    (1, A, "news", "rejected_invalid_body"),
    (None, A, "news", "denied_unauthenticated"),
]
actual = [(r["actor_editor_id"], r["action"], r["target_slug"], r["decision"]) for r in rows]
if actual != expected:
    sys.exit(f"FAIL: audit rows mismatch\nexpected ({len(expected)}): {expected}\nactual   ({len(actual)}): {actual}")
if any(not r.get("client_ip") for r in rows):
    sys.exit("FAIL: some audit rows have no client_ip")
if rows[-1]["client_ip"] != "127.0.0.1":
    sys.exit(f"FAIL: spawned-instance row client_ip expected 127.0.0.1, got {rows[-1]['client_ip']}")
for secret in markers + ["LABMARK-SPAWN", "demo_editor_token_alpha", "demo_viewer_token_beta", "invalid_token_xyz", "lab-basic-credential", "Bearer"]:
    if secret in raw:
        sys.exit(f"FAIL: '{secret}' leaked into cms_audit_logs")
print(f"PASS [4a]: all {len(actual)} update attempts matched 1-to-1 in cms_audit_logs (allowed / denied / rejected) with no body marker or token.")
PY

docker compose exec -T api python3 - <<'PY' || fail "audit log privilege check failed"
import os, sys, psycopg

with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
    if conn.execute("SELECT usesuper FROM pg_user WHERE usename = current_user").fetchone()[0] is not False:
        sys.exit("FAIL: app DB role is superuser")
    # 正の対照：追記はできる（ロールバックして残さない）
    try:
        with conn.transaction():
            conn.execute("INSERT INTO cms_audit_logs (action, target_slug, decision) VALUES ('probe', 'probe', 'probe')")
            raise RuntimeError("rollback")
    except RuntimeError:
        pass
    except psycopg.Error as e:
        sys.exit(f"FAIL: app role cannot INSERT into cms_audit_logs (sqlstate={e.sqlstate})")
    for label, sql in (
        ("select_audit", "SELECT * FROM cms_audit_logs LIMIT 1"),
        ("update_audit", "UPDATE cms_audit_logs SET decision = 'allowed'"),
        ("delete_audit", "DELETE FROM cms_audit_logs"),
        ("truncate_audit", "TRUNCATE cms_audit_logs"),
        ("select_editor_display_name", "SELECT display_name FROM cms_editors LIMIT 1"),
        ("update_editor_role", "UPDATE cms_editors SET role = 'editor' WHERE false"),
        ("update_page_slug", "UPDATE cms_pages SET slug = slug WHERE false"),
    ):
        try:
            with conn.transaction():
                conn.execute(sql)
                raise RuntimeError("rollback")
        except RuntimeError:
            sys.exit(f"FAIL: {label} unexpectedly succeeded for the app role")
        except psycopg.Error as e:
            if e.sqlstate != "42501":
                sys.exit(f"FAIL: {label} failed with unexpected sqlstate={e.sqlstate}")
print("PASS [4b]: app role is not superuser; it can only append to cms_audit_logs (SELECT/UPDATE/DELETE/TRUNCATE -> 42501); column grants deny cms_editors.display_name read and cms_pages.slug write, and the missing table UPDATE grant denies cms_editors.role write (42501).")
PY

echo "ALL FIXED VERIFICATION CHECKS PASSED"
