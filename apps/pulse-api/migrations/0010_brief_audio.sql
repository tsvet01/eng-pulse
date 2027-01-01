-- Outside payload: audio can arrive late without making a new version of the brief.
ALTER TABLE briefs ADD COLUMN audio jsonb;
