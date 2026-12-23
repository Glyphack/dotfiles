-- One row per article in the Inbox, written only by Dots.
CREATE TABLE articles (
  url TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  author TEXT NOT NULL DEFAULT '',
  site TEXT NOT NULL DEFAULT '',
  html TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  highlights TEXT NOT NULL DEFAULT '[]',
  progress REAL NOT NULL DEFAULT 0,
  progress_at TEXT NOT NULL DEFAULT '',
  updated_at TEXT NOT NULL
);

-- What the Kobo and the iOS Shortcut did, waiting for Dots. AUTOINCREMENT: an
-- id is never used again, so deleting handled messages cannot hit a new one.
CREATE TABLE messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL,
  article TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL,
  at TEXT NOT NULL
);
CREATE INDEX messages_article ON messages (article);
