-- ─────────────────────────────────────────────────────────────────────────────
-- scripts/check_agent_enrollment_gap.sql            READ-ONLY — changes nothing
--
-- Phases 1–3 (2026_148) went live before Phase 4's enrollment guard. In that
-- window a prospect Claude researched could be enrolled through enroll-one,
-- enroll-batch, enroll-all, POST /sequences/enroll or push-to-target before its
-- research was approved. Run this after deploying Phase 4 to see whether that
-- happened. Same rule as services/agentResearch/enrollmentGuard.js.
--
--   psql "$DATABASE_URL" -f backend/scripts/check_agent_enrollment_gap.sql
--
-- Empty results = nothing to do.
-- ─────────────────────────────────────────────────────────────────────────────

\echo '1) Live enrollments of Claude-researched prospects whose research is not approved'
SELECT se.id                     AS enrollment_id,
       se.status                 AS enrollment_status,
       se.enrolled_at,
       se.next_step_due,
       s.name                    AS sequence_name,
       p.id                      AS prospect_id,
       p.org_id,
       p.first_name || ' ' || p.last_name AS prospect,
       p.created_via,
       p.research_flag_source,
       p.research_status,
       p.research_review_outcome
  FROM sequence_enrollments se
  JOIN prospects p ON p.id = se.prospect_id
  JOIN sequences s ON s.id = se.sequence_id
 WHERE se.status IN ('active', 'paused')
   AND p.deleted_at IS NULL
   AND (COALESCE(p.created_via, '') = 'agent' OR COALESCE(p.research_flag_source, '') = 'agent')
   AND p.research_review_outcome IS DISTINCT FROM 'approved'
 ORDER BY se.enrolled_at;

\echo '2) Anything already queued or sent for those prospects'
SELECT l.id          AS step_log_id,
       l.status,
       l.channel,
       l.step_intent,
       l.fired_at,
       l.prospect_id
  FROM sequence_step_logs l
  JOIN prospects p ON p.id = l.prospect_id
 WHERE l.status IN ('draft', 'scheduled', 'sending', 'sent', 'completed', 'replied')
   AND p.deleted_at IS NULL
   AND (COALESCE(p.created_via, '') = 'agent' OR COALESCE(p.research_flag_source, '') = 'agent')
   AND p.research_review_outcome IS DISTINCT FROM 'approved'
 ORDER BY l.prospect_id, l.id;
