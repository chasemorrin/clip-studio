-- Followers / subscribers each post brought in, where the platform reports it.
ALTER TABLE metrics ADD COLUMN follows INTEGER;          -- Instagram: follows from this post (photos and carousels only)
ALTER TABLE metrics ADD COLUMN profile_visits INTEGER;   -- Instagram: profile visits from this post (photos and carousels only)
ALTER TABLE metrics ADD COLUMN subs_gained INTEGER;      -- YouTube: subscribers gained from this video
ALTER TABLE metrics ADD COLUMN subs_lost INTEGER;

-- The account as a whole: total followers / subscribers, and how many were gained each day.
CREATE TABLE audience (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  platform TEXT NOT NULL,          -- instagram | youtube
  total INTEGER,
  fetched_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, platform)
);
CREATE TABLE audience_days (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  platform TEXT NOT NULL,
  day TEXT NOT NULL,               -- YYYY-MM-DD
  gained INTEGER,                  -- new followers / subscribers that day (net of losses where known)
  PRIMARY KEY (user_id, platform, day)
);
