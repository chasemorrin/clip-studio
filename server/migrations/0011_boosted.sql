-- Ad boosts. ad_boosted: Instagram says the post has (or had) an ad running (sticky once seen).
-- boosted: what you set in the app (1 boosted, 0 not), which wins over Instagram's answer.
ALTER TABLE items ADD COLUMN ad_boosted INTEGER;
ALTER TABLE items ADD COLUMN boosted INTEGER;
