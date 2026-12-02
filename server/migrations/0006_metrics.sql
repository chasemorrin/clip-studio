-- How posted videos are doing: a snapshot each time the server checks (1 hour, 1 day, 3 days, 7 days, then weekly).
CREATE TABLE metrics (
  item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  platform TEXT NOT NULL,            -- instagram | youtube
  fetched_at INTEGER NOT NULL,
  age_hours REAL NOT NULL,           -- hours since it was posted
  views INTEGER, reach INTEGER, likes INTEGER, comments INTEGER, saves INTEGER, shares INTEGER,
  avg_watch_sec REAL,                -- average seconds watched
  watch_pct REAL,                    -- YouTube: average % of the video watched
  skip_rate REAL,                    -- Instagram: % who swiped away in the first seconds
  PRIMARY KEY (item_id, platform, fetched_at)
);
CREATE INDEX metrics_user ON metrics(user_id, fetched_at);

-- Comments on posted videos.
CREATE TABLE comments (
  id TEXT PRIMARY KEY,               -- "ig_<id>" or "yt_<id>"
  item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  platform TEXT NOT NULL,
  author TEXT,
  text TEXT NOT NULL DEFAULT '',
  like_count INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  seen INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX comments_user ON comments(user_id, created_at);

-- When each posted item is next checked, and how many checks it has had.
ALTER TABLE items ADD COLUMN metrics_next_at INTEGER;
ALTER TABLE items ADD COLUMN metrics_checks INTEGER NOT NULL DEFAULT 0;

-- Whether each platform lets Clip Studio read numbers (NULL = fine; otherwise why not).
ALTER TABLE ig_accounts ADD COLUMN insights_error TEXT;
ALTER TABLE yt_accounts ADD COLUMN scopes TEXT;
ALTER TABLE yt_accounts ADD COLUMN analytics_error TEXT;

-- "What's working": Claude's latest read of your results, kept so it isn't asked again every time.
CREATE TABLE insights (
  user_id TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  created_at INTEGER NOT NULL,
  post_count INTEGER NOT NULL,
  body TEXT NOT NULL                 -- JSON: { summary, findings[], suggestions{onScreenText, captions, timing, length}, notes }
);
