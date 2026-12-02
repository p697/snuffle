-- Test packs: until ai.snuffle.ask.pack is on sale, a build that is not from the App Store takes a pack for free
-- (POST /api/v1/ask/test-pack). They are rows in packs with environment 'test'. Each install may take this many per
-- UTC month; 0 turns them off, which the App Store release must do (README, Test packs).
INSERT INTO app_config (key, value) VALUES ('test_packs_per_month', 3);
