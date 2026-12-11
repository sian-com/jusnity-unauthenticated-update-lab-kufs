-- jusnity-cms-update-lab（solution ブランチ：多層修正済み）
-- すべて教材用の架空データ。実在の人物・団体・認証情報ではない。

CREATE TABLE cms_pages (
    slug        TEXT PRIMARY KEY,
    title       TEXT NOT NULL,
    body_html   TEXT NOT NULL,
    sort_order  INTEGER NOT NULL,
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_by  INTEGER
);

CREATE TABLE cms_editors (
    editor_id     INTEGER PRIMARY KEY,
    display_name  TEXT NOT NULL,
    role          TEXT NOT NULL CHECK (role IN ('editor', 'viewer')),
    token_sha256  TEXT NOT NULL UNIQUE
);

-- 更新の試み（許可・拒否）の記録。本文・トークンは持たない
CREATE TABLE cms_audit_logs (
    log_id           BIGSERIAL PRIMARY KEY,
    occurred_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    actor_editor_id  INTEGER,
    action           TEXT NOT NULL,
    target_slug      TEXT NOT NULL,
    decision         TEXT NOT NULL,
    client_ip        TEXT
);

-- 層2：使用を終えた旧申込みフォームの受付データ（legacy_form_entries）は削除した

INSERT INTO cms_pages (slug, title, body_html, sort_order) VALUES
  ('top',    'デモ学園へようこそ', '<p>このサイトは教材用の架空サイトです。</p>', 1),
  ('news',   'お知らせ',           '<p>2026年度の学校案内を掲載しました（教材用）。</p>', 2),
  ('access', '交通案内',           '<p>東京都サンプル区1-2-3（教材用の架空住所）</p>', 3);

-- トークンは平文で持たず SHA-256 の16進表記で持つ（値は教材用の固定デモ値）
INSERT INTO cms_editors (editor_id, display_name, role, token_sha256) VALUES
  (1, 'デモ編集者', 'editor', encode(sha256('demo_editor_token_alpha'::bytea), 'hex')),
  (2, 'デモ閲覧者', 'viewer', encode(sha256('demo_viewer_token_beta'::bytea), 'hex'));

-- アプリ接続ロール（スーパーユーザーではない。必要な表・列・操作だけを許可する）
CREATE ROLE lab_cms_app LOGIN PASSWORD 'lab_cms_app_demo_pass';
REVOKE ALL ON DATABASE lab_cms FROM PUBLIC;
GRANT CONNECT ON DATABASE lab_cms TO lab_cms_app;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO lab_cms_app;
GRANT SELECT ON cms_pages TO lab_cms_app;
GRANT UPDATE (title, body_html, updated_at, updated_by) ON cms_pages TO lab_cms_app;
GRANT SELECT (editor_id, role, token_sha256) ON cms_editors TO lab_cms_app;
-- 教材用に足した関連対策：記録は追記だけ（アプリから読み出し・書き換え・削除はできない）
GRANT INSERT ON cms_audit_logs TO lab_cms_app;
GRANT USAGE ON SEQUENCE cms_audit_logs_log_id_seq TO lab_cms_app;
