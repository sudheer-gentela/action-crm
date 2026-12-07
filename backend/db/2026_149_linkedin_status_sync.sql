-- =====================================================================
-- 2026_149_linkedin_status_sync.sql
--
-- A prospect Claude saved with linkedin_status = 'search' (profile not
-- confirmed) becomes 'verified' as soon as anyone sets a LinkedIn /in/
-- profile URL on it.
--
-- THE GAP (2026_148)
--   linkedin_status is only written by the MCP tools. Every other path that
--   sets linkedin_url — the prospect drawer (PUT/PATCH /prospects/:id), the
--   extension capture, Apollo enrichment, network ingest, CRM sync — leaves
--   it at 'search'. So a rep pastes the profile, the badge still says
--   "Find on LinkedIn", and add_prospects_to_campaign keeps skipping the
--   prospect as linkedin_not_verified.
--
-- THE DECISION
--   Any source counts (agreed 2026-12-07): a real /in/ URL is what 'search'
--   was waiting for, and every message is still approved by a person before
--   it is sent. Done as a trigger so no writer can be missed, now or later.
--
--   Only 'search' rows move. NULL (prospects Claude never touched) stays
--   NULL, and 'verified' never moves back — clearing the URL later does not
--   un-verify, matching the MCP rule that status only moves up.
--
-- Idempotent: CREATE OR REPLACE + DROP TRIGGER IF EXISTS; the backfill
-- only touches rows still in the gap.
-- =====================================================================

BEGIN;

-- The URL test mirrors agentChecks.normalizeLinkedinProfileUrl: any
-- linkedin.com host (www., uk., ie. …), path starting /in/<slug>.
-- Company pages (/company/…) and search links do not count.
CREATE OR REPLACE FUNCTION public.trg_prospects_linkedin_status_sync()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.linkedin_status = 'search'
     AND NEW.linkedin_url ~* '^(https?://)?([a-z0-9-]+\.)*linkedin\.com/in/[^/?#[:space:]]+'
  THEN
    NEW.linkedin_status     := 'verified';
    NEW.linkedin_search_url := NULL;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_prospects_linkedin_status_sync ON public.prospects;

-- OF linkedin_status as well as linkedin_url: covers a write that sets
-- 'search' on a row that already carries a profile URL.
CREATE TRIGGER trg_prospects_linkedin_status_sync
  BEFORE INSERT OR UPDATE OF linkedin_url, linkedin_status ON public.prospects
  FOR EACH ROW EXECUTE FUNCTION public.trg_prospects_linkedin_status_sync();

-- Backfill rows already in the gap (e.g. a rep pasted the URL before this
-- migration). Setting linkedin_url to itself fires the trigger, so the rule
-- lives in one place.
UPDATE public.prospects
   SET linkedin_url = linkedin_url
 WHERE linkedin_status = 'search'
   AND linkedin_url ~* '^(https?://)?([a-z0-9-]+\.)*linkedin\.com/in/[^/?#[:space:]]+';

COMMIT;
