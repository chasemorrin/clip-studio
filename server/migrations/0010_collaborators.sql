-- Instagram collaborators: up to 3 usernames invited on a Reel, photo or carousel. collab_note says
-- why they were left off if Instagram wouldn't take them (the post still went out).
ALTER TABLE items ADD COLUMN collaborators TEXT;
ALTER TABLE items ADD COLUMN collab_note TEXT;
