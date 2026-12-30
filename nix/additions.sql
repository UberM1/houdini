-- What the fork adds to the schema, safe to run on every start: houdini.sql only
-- loads into an empty database, so a running one picks these up here.

ALTER TABLE puffle ADD COLUMN IF NOT EXISTS adoption_limit SMALLINT DEFAULT NULL;
COMMENT ON COLUMN puffle.adoption_limit IS 'How many one penguin may own, if limited';

INSERT INTO puffle (id, parent_id, name, cost, member, favourite_food, favourite_toy, runaway_postcard, adoption_limit)
VALUES (1028, 9, 'Reindeer', 0, TRUE, 113, NULL, NULL, 1)
ON CONFLICT (id) DO NOTHING;
