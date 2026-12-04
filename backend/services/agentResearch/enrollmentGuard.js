// ─────────────────────────────────────────────────────────────────────────────
// services/agentResearch/enrollmentGuard.js
//
// Agreed rule (2026_148): a prospect Claude researched is never enrolled in a
// sequence until a person has approved that research.
//
// "Claude researched" = created by the agent (created_via = 'agent') OR its
// current research came from the agent (research_flag_source = 'agent' —
// set when Claude researched an existing prospect). "Approved" =
// research_review_outcome = 'approved', which only the Research Queue's
// approve (single or bulk) sets.
//
// Every code path that INSERTs sequence_enrollments calls this:
//   routes/sequences.routes.js            POST /enroll
//   routes/prospects.routes.js            assignCampaignAndEnroll (create /
//                                         push-to-target)
//   routes/prospecting-campaigns.routes.js  enroll-all, bulk-activate,
//                                         enroll-one, enroll-batch
// Batch paths skip blocked prospects with reason RESEARCH_NOT_APPROVED and
// enroll the rest; single-prospect paths refuse with MESSAGE. Prospects
// Claude never touched are unaffected.
//
// The rule lives here once — as SQL for set-based candidate queries and as a
// lookup for id lists — so no path can drift from the others.
// ─────────────────────────────────────────────────────────────────────────────
'use strict';

const db = require('../../config/database');

const REASON  = 'research_not_approved';
const CODE    = 'RESEARCH_NOT_APPROVED';
const MESSAGE = "Claude's research on this prospect hasn't been approved yet. " +
  'Approve it in the Research Queue, then enroll.';

/**
 * SQL predicate: TRUE when the prospect (alias `a`) must not be enrolled,
 * FALSE otherwise — never NULL. research_flag_source is NULL on most
 * prospects, and a bare `= 'agent'` would make the whole predicate NULL;
 * callers use it as `AND NOT (...)`, where NOT NULL would silently drop
 * every ordinary prospect from the candidate set.
 */
function blockedSql(a = 'p') {
  return `((COALESCE(${a}.created_via, '') = 'agent' OR COALESCE(${a}.research_flag_source, '') = 'agent')
           AND ${a}.research_review_outcome IS DISTINCT FROM 'approved')`;
}

/**
 * Which of these prospects are blocked. Returns a Set of ids (numbers).
 * `exec` is a pg client or pool (use the caller's client inside a transaction).
 */
async function blockedIds(exec, orgId, prospectIds) {
  const ids = [...new Set((prospectIds || []).map(x => parseInt(x, 10)).filter(Number.isInteger))];
  if (!ids.length) return new Set();
  const r = await (exec || db).query(
    `SELECT p.id FROM prospects p
      WHERE p.org_id = $1 AND p.id = ANY($2::int[]) AND ${blockedSql('p')}`,
    [orgId, ids]
  );
  return new Set(r.rows.map(x => x.id));
}

/** True when this one prospect is blocked. */
async function isBlocked(exec, orgId, prospectId) {
  return (await blockedIds(exec, orgId, [prospectId])).size > 0;
}

module.exports = { REASON, CODE, MESSAGE, blockedSql, blockedIds, isBlocked };
