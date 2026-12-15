-- "Post to Instagram now" (or YouTube) on a post that's scheduled for later: a copy posts now and goes
-- on the calendar at that moment; the original remembers the copy and stays scheduled for the rest.
ALTER TABLE items ADD COLUMN ig_sent_item TEXT;
ALTER TABLE items ADD COLUMN yt_sent_item TEXT;
ALTER TABLE items ADD COLUMN copy_of TEXT;
