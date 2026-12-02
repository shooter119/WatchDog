-- Add optional unit summary (单位简介) to key_sites so basic profile and legacy siteOverview merge cleanly.
ALTER TABLE key_sites ADD COLUMN IF NOT EXISTS summary TEXT NOT NULL DEFAULT '';
