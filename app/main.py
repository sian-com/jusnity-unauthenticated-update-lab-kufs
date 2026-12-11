"""jusnity-cms-update-lab（solution ブランチ：多層修正済み）

教材用に創作した小さな CMS。公開ページの表示と、ページ更新の仕組み
（JSON API とフォームの2つの入口）を持つ。実在のシステムの再現ではない。

修正点:
  1. 更新の入口は設定にかかわらず常にログイン必須（ログイン要否を切り替える設定を廃止）。
  2. 使用を終えた旧申込みフォームの書き出しプログラムを削除（DB の旧データも init.sql から削除）。
  3. （docker-compose.yml）api と db は外へ出られない内部ネットワークだけにつなぐ。
  4. 更新の試みを許可・拒否の両方とも cms_audit_logs に記録する（本文・トークンは記録しない）。
"""
import hashlib
import html
import json
import os
import re
import urllib.parse

import psycopg
from fastapi import FastAPI, Request
from fastapi.responses import HTMLResponse, JSONResponse

DATABASE_URL = os.environ["DATABASE_URL"]
SERVICE_ID = "jusnity-cms-update-lab"
VARIANT = "hardened-solution"

SLUG_RE = re.compile(r"^[a-z0-9-]{1,40}$")
MAX_BODY = 64 * 1024

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)

UNAUTHENTICATED = {"detail": "authentication_required"}
FORBIDDEN = {"detail": "editor_role_required"}


def db():
    return psycopg.connect(DATABASE_URL, autocommit=True)


def render_page(title: str, body_html: str) -> str:
    # CMS の本文は編集者が書いた HTML としてそのまま出す（教材の前提）
    return (
        "<!doctype html><html lang=\"ja\"><head><meta charset=\"utf-8\">"
        f"<title>{html.escape(title)} | デモ学園（教材用）</title></head><body>"
        f"<header><a href=\"/\">デモ学園（教材用の架空サイト）</a></header>"
        f"<main><h1>{html.escape(title)}</h1><div id=\"page-body\">{body_html}</div></main>"
        "</body></html>"
    )


def client_ip(request: Request):
    ip = request.headers.get("x-real-ip") or (request.client.host if request.client else "")
    return ip[:64] or None


def audit_target(slug: str) -> str:
    # パスの値は利用者が決めるので、記録する前に長さと文字を制限する
    return slug if SLUG_RE.match(slug) else "invalid-slug"


def write_audit(conn, actor, action: str, slug: str, decision: str, request: Request):
    conn.execute(
        "INSERT INTO cms_audit_logs (actor_editor_id, action, target_slug, decision, client_ip) "
        "VALUES (%s, %s, %s, %s, %s)",
        (actor, action, audit_target(slug), decision, client_ip(request)),
    )


def lookup_editor(request: Request):
    auth = request.headers.get("authorization", "")
    scheme, _, token = auth.partition(" ")
    token = token.strip()
    if scheme.lower() != "bearer" or not token:
        return None
    digest = hashlib.sha256(token.encode("utf-8")).hexdigest()
    with db() as conn:
        return conn.execute(
            "SELECT editor_id, role FROM cms_editors WHERE token_sha256 = %s", (digest,)
        ).fetchone()


def authorize_update(request: Request, action: str, slug: str):
    """常にログインと editor の役割を確かめる。拒否したら記録して応答を返す。"""
    who = lookup_editor(request)
    if who is None:
        with db() as conn:
            write_audit(conn, None, action, slug, "denied_unauthenticated", request)
        return None, JSONResponse(UNAUTHENTICATED, status_code=401)
    if who[1] != "editor":
        with db() as conn:
            write_audit(conn, who[0], action, slug, "denied_forbidden", request)
        return None, JSONResponse(FORBIDDEN, status_code=403)
    return who[0], None


def reject(editor_id, action, slug, decision, request, status, detail):
    with db() as conn:
        write_audit(conn, editor_id, action, slug, decision, request)
    return JSONResponse({"detail": detail}, status_code=status)


def apply_update(editor_id: int, action: str, slug: str, title: str, body_html: str, request: Request):
    # 更新と記録を1つのトランザクションにする（記録できなければ更新もしない）
    with psycopg.connect(DATABASE_URL) as conn:
        cur = conn.execute(
            "UPDATE cms_pages SET title = %s, body_html = %s, updated_at = now(), updated_by = %s WHERE slug = %s",
            (title, body_html, editor_id, slug),
        )
        if cur.rowcount != 1:
            conn.rollback()
            return False
        write_audit(conn, editor_id, action, slug, "allowed", request)
    return True


def validate_fields(title, body_html):
    if not isinstance(title, str) or not isinstance(body_html, str):
        return False
    if not (1 <= len(title) <= 200) or len(body_html) > MAX_BODY:
        return False
    return True


@app.get("/ready")
def ready():
    with db() as conn:
        n = conn.execute("SELECT count(*) FROM cms_pages").fetchone()[0]
    return {"service": SERVICE_ID, "variant": VARIANT, "pages_seeded": n}


@app.get("/", response_class=HTMLResponse)
def index():
    with db() as conn:
        rows = conn.execute("SELECT slug, title FROM cms_pages ORDER BY sort_order").fetchall()
    links = "".join(
        f"<li><a href=\"/pages/{html.escape(s)}\">{html.escape(t)}</a></li>" for s, t in rows
    )
    return HTMLResponse(render_page("トップ", f"<ul>{links}</ul>"))


@app.get("/pages/{slug}", response_class=HTMLResponse)
def show_page(slug: str):
    if not SLUG_RE.match(slug):
        return HTMLResponse("not found", status_code=404)
    with db() as conn:
        row = conn.execute("SELECT title, body_html FROM cms_pages WHERE slug = %s", (slug,)).fetchone()
    if row is None:
        return HTMLResponse("not found", status_code=404)
    return HTMLResponse(render_page(row[0], row[1]))


@app.get("/cms/api/pages/{slug}")
def get_page_json(slug: str):
    if not SLUG_RE.match(slug):
        return JSONResponse({"detail": "not_found"}, status_code=404)
    with db() as conn:
        row = conn.execute(
            "SELECT slug, title, body_html, updated_at FROM cms_pages WHERE slug = %s", (slug,)
        ).fetchone()
    if row is None:
        return JSONResponse({"detail": "not_found"}, status_code=404)
    return {"slug": row[0], "title": row[1], "body_html": row[2], "updated_at": row[3].isoformat()}


# 更新の入口1：JSON API（常にログイン必須）
@app.put("/cms/api/pages/{slug}")
async def update_page_api(slug: str, request: Request):
    action = "page_update_api"
    editor_id, denied = authorize_update(request, action, slug)
    if denied is not None:
        return denied
    if not SLUG_RE.match(slug):
        return reject(editor_id, action, slug, "rejected_not_found", request, 404, "not_found")
    raw = await request.body()
    try:
        data = json.loads(raw.decode("utf-8")) if len(raw) <= MAX_BODY * 2 else None
    except (UnicodeDecodeError, json.JSONDecodeError):
        data = None
    if not isinstance(data, dict) or not validate_fields(data.get("title"), data.get("body_html")):
        return reject(editor_id, action, slug, "rejected_invalid_body", request, 422, "invalid_body")
    if not apply_update(editor_id, action, slug, data["title"], data["body_html"], request):
        return reject(editor_id, action, slug, "rejected_not_found", request, 404, "not_found")
    return {"slug": slug, "updated": True}


# 更新の入口2：旧編集画面のフォーム送信（常にログイン必須）
@app.post("/cms/edit/{slug}")
async def update_page_form(slug: str, request: Request):
    action = "page_update_form"
    editor_id, denied = authorize_update(request, action, slug)
    if denied is not None:
        return denied
    if not SLUG_RE.match(slug):
        return reject(editor_id, action, slug, "rejected_not_found", request, 404, "not_found")
    raw = await request.body()
    try:
        form = urllib.parse.parse_qs(raw.decode("utf-8"), keep_blank_values=True) if len(raw) <= MAX_BODY * 4 else {}
    except UnicodeDecodeError:
        form = {}
    title = (form.get("title") or [None])[0]
    body_html = (form.get("body_html") or [None])[0]
    if not validate_fields(title, body_html):
        return reject(editor_id, action, slug, "rejected_invalid_body", request, 422, "invalid_body")
    if not apply_update(editor_id, action, slug, title, body_html, request):
        return reject(editor_id, action, slug, "rejected_not_found", request, 404, "not_found")
    return {"slug": slug, "updated": True}
