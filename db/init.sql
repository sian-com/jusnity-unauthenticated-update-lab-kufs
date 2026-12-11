-- jusnity-cms-update-lab（main ブランチ：脆弱性のある構成）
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

-- 更新の記録用の表（main では使われていない）
CREATE TABLE cms_audit_logs (
    log_id           BIGSERIAL PRIMARY KEY,
    occurred_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    actor_editor_id  INTEGER,
    action           TEXT NOT NULL,
    target_slug      TEXT NOT NULL,
    decision         TEXT NOT NULL,
    client_ip        TEXT
);

-- 使用を終えた旧申込みフォームの受付データ（2009〜2017年。削除されずに残っている）
CREATE TABLE legacy_form_entries (
    entry_id     INTEGER PRIMARY KEY,
    form_kind    TEXT NOT NULL,
    full_name    TEXT NOT NULL,
    address      TEXT NOT NULL,
    phone        TEXT NOT NULL,
    email        TEXT NOT NULL,
    birth_date   DATE,
    note         TEXT,
    received_on  DATE NOT NULL
);

INSERT INTO cms_pages (slug, title, body_html, sort_order) VALUES
  ('top',    'デモ学園へようこそ', '<p>このサイトは教材用の架空サイトです。</p>', 1),
  ('news',   'お知らせ',           '<p>2026年度の学校案内を掲載しました（教材用）。</p>', 2),
  ('access', '交通案内',           '<p>東京都サンプル区1-2-3（教材用の架空住所）</p>', 3);

-- トークンは平文で持たず SHA-256 の16進表記で持つ（値は教材用の固定デモ値）
INSERT INTO cms_editors (editor_id, display_name, role, token_sha256) VALUES
  (1, 'デモ編集者', 'editor', encode(sha256('demo_editor_token_alpha'::bytea), 'hex')),
  (2, 'デモ閲覧者', 'viewer', encode(sha256('demo_viewer_token_beta'::bytea), 'hex'));

INSERT INTO legacy_form_entries VALUES
  (1, '資料請求',                 '山田 太郎', '東京都サンプル区1-1-1', '090-0000-0011', 'taro.yamada@example.invalid',    '1990-04-01', NULL, '2009-06-12'),
  (2, 'オープンキャンパス申込み', '佐藤 花子', '東京都サンプル区2-2-2', '090-0000-0022', 'hanako.sato@example.invalid',    '1992-08-15', NULL, '2011-07-20'),
  (3, '住所変更の届け',           '鈴木 一郎', '東京都サンプル区3-3-3', '090-0000-0033', 'ichiro.suzuki@example.invalid',  NULL,         NULL, '2013-02-05'),
  (4, '問い合わせ',               '伊藤 美咲', '東京都サンプル区4-4-4', '090-0000-0044', 'misaki.ito@example.invalid',     NULL,         NULL, '2014-10-30'),
  (5, '欠席の届け',               '渡辺 健太', '東京都サンプル区5-5-5', '090-0000-0055', 'kenta.watanabe@example.invalid', '1995-01-23', '体調不良のため欠席（教材用の架空データ）', '2016-05-09'),
  (6, '資料請求',                 '中村 彩',   '東京都サンプル区6-6-6', '090-0000-0066', 'aya.nakamura@example.invalid',   NULL,         NULL, '2017-03-01');

-- アプリ接続ロール（スーパーユーザーではないが、全表に全権限）
CREATE ROLE lab_cms_app LOGIN PASSWORD 'lab_cms_app_demo_pass';
GRANT CONNECT ON DATABASE lab_cms TO lab_cms_app;
GRANT USAGE ON SCHEMA public TO lab_cms_app;
GRANT ALL ON ALL TABLES IN SCHEMA public TO lab_cms_app;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO lab_cms_app;
