-- Posts made outside Clip Studio (straight in Instagram or YouTube), brought in so Results and
-- "What's working" cover the whole account. They never show on the calendar.
ALTER TABLE items ADD COLUMN source TEXT;
CREATE TABLE IF NOT EXISTS imports (
  user_id TEXT NOT NULL,
  platform TEXT NOT NULL,
  last_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, platform)
);
