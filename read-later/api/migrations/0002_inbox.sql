-- The Inbox is one value: what Dots uploaded last, as it came. Its version is
-- made by Dots, to see whether an upload is needed.
DROP TABLE articles;
CREATE TABLE inbox (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  articles TEXT NOT NULL,
  version TEXT NOT NULL
);
INSERT INTO inbox VALUES (1, '[]', '');
DROP INDEX messages_article;
