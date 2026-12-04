-- ─────────────────────────────────────────────────────────────────────────────
-- 2026_148_agent_research.sql
--
-- Claude as the research interface, GoWarm as the store. Claude (on the rep's
-- own plan) does the web research and drafting; GoWarm's MCP tools only STORE
-- and CHECK what it sends. Nothing here causes a server-side AI call.
--
-- WHAT THIS ADDS
--
--   account_research          one row per research run Claude saves for an
--                             account: the brief plus its review state.
--   research_sources          the web pages a run (or a prospect's research)
--                             was based on. Every signal must point at one.
--   account_research_signals  why-now signals HELD with their run until a
--                             person approves the account research. Only then
--                             are they published to entity_signals.
--   entity_signals.source_id  which research source a published signal came
--                             from (NULL for every non-research writer).
--   prospects.*               linkedin_status, linkedin_search_url,
--                             approach_role, agent_drafts.
--   idx_prospects_email_lower prospect matching by email is case-insensitive.
--
-- ACCOUNT RESEARCH LIFECYCLE (account_research.status)
--
--   ready_for_review   saved by Claude; waiting on a person. At most one per
--                      account — saving a new run marks the older pending one
--                      'superseded' (its held signals become 'discarded').
--   approved           a person approved it. At most one per account. On
--                      approval the app publishes the held signals and copies
--                      the brief into accounts.research_notes.
--   rejected           a person rejected it; review_reason is required.
--   superseded         replaced: an older pending run when a newer one is
--                      saved, or the previously approved run when a newer one
--                      is approved. The approved run stays in force until a
--                      newer run is approved (a pending re-research never
--                      takes it away).
--
-- WHY SIGNALS ARE HELD (account_research_signals) AND NOT WRITTEN STRAIGHT TO
-- entity_signals: entity_signals feeds campaign targeting
-- (CampaignSignalEngine), the rep's action queue (SignalActionSurfacer) and the
-- Work panel. Writing on save would create rep actions from research nobody had
-- reviewed. Held rows are never deleted when a run is rejected or superseded —
-- they're marked 'discarded' — so nothing Claude found is lost.
--
-- publish_outcome / publish_reason on a held signal:
--   pending      run not yet approved
--   published    written to entity_signals (entity_signal_id set)
--   skipped      approval ran, but SignalService's reconciliation kept the
--                existing value; publish_reason is its reason
--                ('rep_override' | 'stale_incoming' | 'lower_confidence')
--   discarded    the run was rejected or superseded before approval
--
-- research_sources rows belong to an account research run, to a prospect's
-- research, or both (a source Claude used for a person at a researched
-- account). At least one link is required. A run's sources are deleted with
-- the run (CASCADE); the app never deletes runs, it supersedes them.
--
-- PROSPECT COLUMNS
--   linkedin_status      'verified' = Claude found the person's /in/ profile;
--                        'search'   = Claude could only give a LinkedIn search
--                        URL (linkedin_search_url). NULL for every prospect not
--                        written by the agent. The pairing rules (verified ⇒
--                        /in/ URL, search ⇒ search URL) are enforced in the app,
--                        not here: a CHECK would make the existing prospect edit
--                        screen fail when a rep clears the LinkedIn URL.
--   approach_role        champion | economic_buyer | technical_evaluator |
--                        referral_path.
--   agent_drafts         Claude's drafts keyed by step intent, e.g.
--                        { "connection_request": {...}, "post_accept_message": {...} }.
--                        Read by SequenceStepFirer when that step comes due;
--                        the result lands in the existing drafts queue
--                        (sequence_step_logs status='draft').
--
-- Per-prospect research itself reuses the 2026_147 columns (research_notes,
-- research_meta.ai_research, research_status='ready_for_review',
-- research_flag_source='agent', created_via='agent') so the existing Research
-- Queue and approve/reject routes handle it unchanged.
--
-- NOTE: on a large prospects table, prefer creating the email index
-- CONCURRENTLY outside a transaction to avoid a write lock:
--   CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_prospects_email_lower
--     ON prospects (org_id, lower(email))
--     WHERE email IS NOT NULL AND deleted_at IS NULL;
-- The in-transaction form below is fine at current volume.
--
-- Idempotent. NUMBERING: 147 = research_pipeline. This is 148.
-- ─────────────────────────────────────────────────────────────────────────────
BEGIN;

-- ── account_research ─────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS account_research (
  id                serial PRIMARY KEY,
  org_id            integer      NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
  account_id        integer      NOT NULL REFERENCES accounts(id)      ON DELETE CASCADE,
  brief             text         NOT NULL,
  status            varchar(20)  NOT NULL DEFAULT 'ready_for_review',
  created_by        integer      REFERENCES users(id) ON DELETE SET NULL,
  mcp_client        varchar(100),
  created_at        timestamptz  NOT NULL DEFAULT now(),
  updated_at        timestamptz  NOT NULL DEFAULT now(),
  reviewed_by       integer      REFERENCES users(id) ON DELETE SET NULL,
  reviewed_at       timestamptz,
  review_reason     text,
  superseded_at     timestamptz,
  superseded_by_id  integer      REFERENCES account_research(id) ON DELETE SET NULL
);

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_account_research_status') THEN
    ALTER TABLE account_research ADD CONSTRAINT chk_account_research_status CHECK (
      status IN ('ready_for_review','approved','rejected','superseded'));
  END IF;
  -- A reject needs a reason (same rule as prospect research).
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_account_research_reject_reason') THEN
    ALTER TABLE account_research ADD CONSTRAINT chk_account_research_reject_reason CHECK (
      status <> 'rejected' OR (review_reason IS NOT NULL AND btrim(review_reason) <> ''));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_account_research_brief') THEN
    ALTER TABLE account_research ADD CONSTRAINT chk_account_research_brief CHECK (
      btrim(brief) <> '' AND length(brief) <= 20000);
  END IF;
END $$;

-- One approved and one pending run per account. These are what make "approve"
-- and "save a new run" safe under two people clicking at once.
CREATE UNIQUE INDEX IF NOT EXISTS uq_account_research_approved
  ON account_research (account_id) WHERE status = 'approved';
CREATE UNIQUE INDEX IF NOT EXISTS uq_account_research_pending
  ON account_research (account_id) WHERE status = 'ready_for_review';

-- Review queue (Accounts tab) and account panel history.
CREATE INDEX IF NOT EXISTS idx_account_research_review
  ON account_research (org_id, created_at DESC) WHERE status = 'ready_for_review';
CREATE INDEX IF NOT EXISTS idx_account_research_account
  ON account_research (account_id, created_at DESC);

DROP TRIGGER IF EXISTS trg_account_research_updated_at ON account_research;
CREATE TRIGGER trg_account_research_updated_at
  BEFORE UPDATE ON account_research
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── research_sources ─────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS research_sources (
  id                   serial PRIMARY KEY,
  org_id               integer      NOT NULL REFERENCES organizations(id)    ON DELETE CASCADE,
  account_research_id  integer      REFERENCES account_research(id)          ON DELETE CASCADE,
  account_id           integer      REFERENCES accounts(id)                  ON DELETE CASCADE,
  prospect_id          integer      REFERENCES prospects(id)                 ON DELETE CASCADE,
  url                  text         NOT NULL,
  title                varchar(500),
  publisher            varchar(255),
  published_at         date,
  excerpt              varchar(300),
  source_type          varchar(20)  NOT NULL DEFAULT 'other',
  retrieved_at         timestamptz,
  created_by           integer      REFERENCES users(id) ON DELETE SET NULL,
  mcp_client           varchar(100),
  created_at           timestamptz  NOT NULL DEFAULT now()
);

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_research_sources_link') THEN
    ALTER TABLE research_sources ADD CONSTRAINT chk_research_sources_link CHECK (
      account_research_id IS NOT NULL OR prospect_id IS NOT NULL);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_research_sources_url') THEN
    ALTER TABLE research_sources ADD CONSTRAINT chk_research_sources_url CHECK (
      url ~* '^https?://[^[:space:]]+$' AND length(url) <= 2000);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_research_sources_type') THEN
    ALTER TABLE research_sources ADD CONSTRAINT chk_research_sources_type CHECK (
      source_type IN ('news','company_site','press_release','job_post','linkedin','filing','other'));
  END IF;
END $$;

-- The same page once per run, and once per prospect's own research.
CREATE UNIQUE INDEX IF NOT EXISTS uq_research_sources_run_url
  ON research_sources (account_research_id, url) WHERE account_research_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_research_sources_prospect_url
  ON research_sources (prospect_id, url) WHERE account_research_id IS NULL AND prospect_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_research_sources_prospect
  ON research_sources (prospect_id) WHERE prospect_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_research_sources_account
  ON research_sources (account_id) WHERE account_id IS NOT NULL;

-- ── account_research_signals (held until approval) ───────────────────────────
CREATE TABLE IF NOT EXISTS account_research_signals (
  id                   serial PRIMARY KEY,
  org_id               integer      NOT NULL REFERENCES organizations(id)   ON DELETE CASCADE,
  account_research_id  integer      NOT NULL REFERENCES account_research(id) ON DELETE CASCADE,
  account_id           integer      NOT NULL REFERENCES accounts(id)        ON DELETE CASCADE,
  key                  varchar(100) NOT NULL,
  label                varchar(255),
  value                jsonb,
  observed_at          timestamptz  NOT NULL DEFAULT now(),
  confidence           varchar(10)  NOT NULL DEFAULT 'medium',
  -- Every signal needs a source (the brief's rule). The app also checks the
  -- source belongs to the same run.
  source_id            integer      NOT NULL REFERENCES research_sources(id) ON DELETE CASCADE,
  publish_outcome      varchar(20)  NOT NULL DEFAULT 'pending',
  publish_reason       varchar(30),
  entity_signal_id     integer      REFERENCES entity_signals(id) ON DELETE SET NULL,
  published_at         timestamptz,
  created_at           timestamptz  NOT NULL DEFAULT now()
);

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_ars_confidence') THEN
    ALTER TABLE account_research_signals ADD CONSTRAINT chk_ars_confidence CHECK (
      confidence IN ('high','medium','low'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_ars_publish_outcome') THEN
    ALTER TABLE account_research_signals ADD CONSTRAINT chk_ars_publish_outcome CHECK (
      publish_outcome IN ('pending','published','skipped','discarded'));
  END IF;
END $$;

-- One value per key per run — mirrors entity_signals' one-row-per-key rule.
CREATE UNIQUE INDEX IF NOT EXISTS uq_ars_run_key
  ON account_research_signals (account_research_id, key);
CREATE INDEX IF NOT EXISTS idx_ars_account
  ON account_research_signals (account_id);

-- ── entity_signals.source_id ─────────────────────────────────────────────────
ALTER TABLE entity_signals
  ADD COLUMN IF NOT EXISTS source_id integer REFERENCES research_sources(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS idx_entity_signals_source
  ON entity_signals (source_id) WHERE source_id IS NOT NULL;

-- ── prospects ────────────────────────────────────────────────────────────────
ALTER TABLE prospects
  ADD COLUMN IF NOT EXISTS linkedin_status      varchar(10),
  ADD COLUMN IF NOT EXISTS linkedin_search_url  varchar(1000),
  ADD COLUMN IF NOT EXISTS approach_role        varchar(30),
  ADD COLUMN IF NOT EXISTS agent_drafts         jsonb;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_prospect_linkedin_status') THEN
    ALTER TABLE prospects ADD CONSTRAINT chk_prospect_linkedin_status CHECK (
      linkedin_status IS NULL OR linkedin_status IN ('search','verified'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_prospect_approach_role') THEN
    ALTER TABLE prospects ADD CONSTRAINT chk_prospect_approach_role CHECK (
      approach_role IS NULL OR approach_role IN
        ('champion','economic_buyer','technical_evaluator','referral_path'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_prospect_agent_drafts') THEN
    ALTER TABLE prospects ADD CONSTRAINT chk_prospect_agent_drafts CHECK (
      agent_drafts IS NULL OR jsonb_typeof(agent_drafts) = 'object');
  END IF;
END $$;

-- Case-insensitive email match for upsert_prospect (the existing
-- idx_prospects_email is on the raw value, so lower(email) can't use it).
CREATE INDEX IF NOT EXISTS idx_prospects_email_lower
  ON prospects (org_id, lower(email))
  WHERE email IS NOT NULL AND deleted_at IS NULL;

COMMENT ON TABLE account_research IS
  'Account research runs saved by Claude via MCP (2026_148). Reviewed by a person; approval publishes held signals and copies the brief to accounts.research_notes.';
COMMENT ON TABLE research_sources IS
  'Web sources behind account research runs and prospect research saved via MCP (2026_148).';
COMMENT ON TABLE account_research_signals IS
  'Why-now signals held with an account research run until approval, then published to entity_signals (2026_148).';
COMMENT ON COLUMN entity_signals.source_id IS
  'research_sources row a signal was published from (agent research). NULL for every other writer.';
COMMENT ON COLUMN prospects.linkedin_status IS
  'Agent-written prospects only: verified = /in/ profile found; search = only a LinkedIn search URL (linkedin_search_url).';
COMMENT ON COLUMN prospects.approach_role IS
  'Agent-written: champion | economic_buyer | technical_evaluator | referral_path.';
COMMENT ON COLUMN prospects.agent_drafts IS
  'Claude''s drafts keyed by step intent (connection_request, post_accept_message). Used by SequenceStepFirer when the step comes due.';

COMMIT;
