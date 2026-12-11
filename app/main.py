"""jusnity-cms-update-lab（main ブランチ：脆弱性のある構成）

教材用に創作した小さな CMS。公開ページの表示と、ページ更新の仕組み
（JSON API とフォームの2つの入口）を持つ。実在のシステムの再現ではない。

この構成に意図的に残している問題:
  1. 更新の入口のログイン要否を環境変数 CMS_REQUIRE_LOGIN で切り替えられ、
     docker-compose.yml で "false"（ログイン不要）の設定のままになっている。
  2. 使用を終えた古いプログラム（旧申込みフォームの書き出し /legacy/form-export）と
     古い申込みデータ（DB の legacy_form_entries）が残ったままになっている。
  3. 更新の操作が cms_audit_logs に記録されない（表はあるが使っていない）。
"""
import csv
import hashlib
import html
import io
import json
import os
import re
import urllib.parse

import psycopg
from fastapi import FastAPI, Request
from fastapi.responses import HTMLResponse, JSONResponse, PlainTextResponse

DATABASE_URL = os.environ["DATABASE_URL"]
SERVICE_ID = "jusnity-cms-update-lab"
VARIANT = "vulnerable-main"

# 設定の残り：既定はログイン必須だが、環境変数で外せる作りになっている
REQUIRE_LOGIN = os.environ.get("CMS_REQUIRE_LOGIN", "true").strip().lower() == "true"

SLUG_RE = re.compile(r"^[a-z0-9-]{1,40}$")
MAX_BODY = 64 * 1024

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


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


def check_update_permission(request: Request):
    """更新してよいかを確かめる。問題なければ None を返す。"""
    if not REQUIRE_LOGIN:
        # ログイン不要の設定のまま：誰が送っても更新できる
        return None
    who = lookup_editor(request)
    if who is None:
        return JSONResponse({"detail": "authentication_required"}, status_code=401)
    if who[1] != "editor":
        return JSONResponse({"detail": "editor_role_required"}, status_code=403)
    return None


def apply_update(slug: str, title: str, body_html: str):
    with db() as conn:
        cur = conn.execute(
            "UPDATE cms_pages SET title = %s, body_html = %s, updated_at = now() WHERE slug = %s",
            (title, body_html, slug),
        )
        return cur.rowcount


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


# 更新の入口1：JSON API
@app.put("/cms/api/pages/{slug}")
async def update_page_api(slug: str, request: Request):
    denied = check_update_permission(request)
    if denied is not None:
        return denied
    if not SLUG_RE.match(slug):
        return JSONResponse({"detail": "not_found"}, status_code=404)
    raw = await request.body()
    try:
        data = json.loads(raw.decode("utf-8")) if len(raw) <= MAX_BODY * 2 else None
    except (UnicodeDecodeError, json.JSONDecodeError):
        data = None
    if not isinstance(data, dict) or not validate_fields(data.get("title"), data.get("body_html")):
        return JSONResponse({"detail": "invalid_body"}, status_code=422)
    if apply_update(slug, data["title"], data["body_html"]) != 1:
        return JSONResponse({"detail": "not_found"}, status_code=404)
    return {"slug": slug, "updated": True}


# 更新の入口2：旧編集画面のフォーム送信（application/x-www-form-urlencoded）
@app.post("/cms/edit/{slug}")
async def update_page_form(slug: str, request: Request):
    denied = check_update_permission(request)
    if denied is not None:
        return denied
    if not SLUG_RE.match(slug):
        return JSONResponse({"detail": "not_found"}, status_code=404)
    raw = await request.body()
    try:
        form = urllib.parse.parse_qs(raw.decode("utf-8"), keep_blank_values=True) if len(raw) <= MAX_BODY * 4 else {}
    except UnicodeDecodeError:
        form = {}
    title = (form.get("title") or [None])[0]
    body_html = (form.get("body_html") or [None])[0]
    if not validate_fields(title, body_html):
        return JSONResponse({"detail": "invalid_body"}, status_code=422)
    if apply_update(slug, title, body_html) != 1:
        return JSONResponse({"detail": "not_found"}, status_code=404)
    return {"slug": slug, "updated": True}


# 使用を終えた古いプログラム：旧申込みフォームの受付データを CSV で書き出す（2017年で使用終了のまま残置）
@app.get("/legacy/form-export")
def legacy_form_export():
    with db() as conn:
        rows = conn.execute(
            "SELECT entry_id, form_kind, full_name, address, phone, email, birth_date, note, received_on "
            "FROM legacy_form_entries ORDER BY entry_id"
        ).fetchall()
    buf = io.StringIO()
    w = csv.writer(buf)
    w.writerow(["entry_id", "form_kind", "full_name", "address", "phone", "email", "birth_date", "note", "received_on"])
    for r in rows:
        w.writerow(["" if v is None else str(v) for v in r])
    return PlainTextResponse(buf.getvalue(), media_type="text/csv; charset=utf-8")
