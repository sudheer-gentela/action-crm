// ─────────────────────────────────────────────────────────────────────────────
// services/agentResearch/AgentResearchService.js
//
// Claude as the research interface, GoWarm as the store (migration 2026_148).
// Claude does the web research and drafting on the rep's own plan; this
// service only READS what GoWarm already knows and STORES and CHECKS what
// Claude sends. It never calls an AI model.
//
// Shared by the MCP tools (mcp-server.mjs) and the REST routes the GoWarm
// screens use, so both see the same account match and the same rules.
//
// READS:
//   findAccounts        one account matcher for every tool: by id, else by
//                       normalised domain, else by exact name. Returns every
//                       candidate so the caller can say "which one?" rather
//                       than us guessing.
//   getAccountContext   what Claude must know before researching a company:
//                       the account, its research (approved / pending /
//                       older server notes), published signals, prospects
//                       across ALL owners with a contacted flag, CRM contacts
//                       and deals.
//   getDraftingRules    the rules Claude's saved research and drafts are
//                       checked against: limits, banned phrases, required
//                       disclaimers, pitch/value props/personas, the signal
//                       catalog and value shapes, source rules.
//
// WRITES (every one org-scoped from the token's user, every one a draft that a
// person approves in GoWarm):
//   saveAccountResearch     a research run (brief + sources + held signals) on
//                           an account, waiting for review. Replaces an older
//                           pending run; never touches the approved one.
//   upsertProspect          match by LinkedIn slug, then email; create with
//                           research waiting for review, or fill blanks on a
//                           match. Never calls the server research pipeline.
//   saveProspectDrafts      connection note + post-accept follow-up into
//                           prospects.agent_drafts; the firer turns them into
//                           queue drafts when each step comes due.
//   addProspectsToCampaign  assign (not enroll) eligible prospects to a
//                           campaign whose sequence has no server-side AI.
//
// Visibility: getAccountContext shows every prospect at the account whatever
// the owner, matching the existing account prospecting view
// (accountProspecting.service getAccountOverview). Claude needs that to avoid
// approaching someone a colleague is already working.
// ─────────────────────────────────────────────────────────────────────────────
'use strict';

const db = require('../../config/database');
const { normalizeDomain } = require('../domainResolver');
const {
  resolveConnectionNoteMax,
  DEFAULT_CONNECTION_NOTE_MAX,
  MAX_CONNECTION_NOTE_MAX,
  SIGNAL_KEY_RE,
} = require('../../config/prospectingConfigSchema');
const { resolveAccountId } = require('../domainResolver');
const SkillContextService = require('../SkillContextService');
const OutreachValidator = require('../OutreachValidator');
const SignalRegistryService = require('../SignalRegistryService');
const SignalService = require('../SignalService');
const CampaignAccess = require('../CampaignAccess');
const ResearchPipeline = require('../research/ResearchPipelineService');
const checks = require('./agentChecks');

const { APPROACH_ROLES, LINKEDIN_STATUSES, SOURCE_TYPES, LIMITS } = checks;
const DRAFT_INTENTS     = ['connection_request', 'post_accept_message'];
const BRIEF_MAX_CHARS   = LIMITS.briefChars;
const EXCERPT_MAX_CHARS = LIMITS.excerptChars;
const PRE_OUTREACH_STAGES = ['target', 'research'];     // = ResearchPipelineService
const AGENT_PENDING_STATUSES = ['queued', 'researching', 'ready_for_review'];
const MAX_CAMPAIGN_BATCH = 100;

// Expected signal value per catalog predicate type — what
// SignalPredicateEvaluator can actually test. Told to Claude so a catalogued
// signal it saves can drive campaign targeting rather than read as 'unknown'.
const VALUE_SHAPES = {
  boolean: 'true or false',
  number:  'a number, e.g. 250',
  set:     'a string or an array of strings, e.g. "Series B" or ["Salesforce","HubSpot"]',
  geo:     'a string or an array of strings naming places, e.g. "US" or ["US","UK"]',
  recency: 'an ISO date of the event, e.g. "2026-11-14"',
};

const PROSPECT_LIMIT = 200;
const CONTACT_LIMIT  = 100;
const DEAL_LIMIT     = 50;
const LEGACY_NOTES_CLIP = 4000;

function clip(s, n) {
  if (typeof s !== 'string') return s ?? null;
  return s.length > n ? `${s.slice(0, n)}…` : s;
}

function fullName(first, last) {
  const n = `${first || ''} ${last || ''}`.trim();
  return n || null;
}

// The stored domain, normalised in SQL the same way normalizeDomain() treats
// input: lower-case, no protocol, no leading www., no path/port, no trailing
// dot. resolveAccountId matches LOWER(domain) exactly, which misses accounts
// typed by hand as "https://www.acme.com/"; this matcher does not.
const STORED_DOMAIN_SQL = (alias) => `rtrim(split_part(split_part(
    regexp_replace(regexp_replace(lower(btrim(${alias}.domain)), '^https?://', ''), '^www\\.', ''),
    '/', 1), ':', 1), '.')`;

function accountCandidate(r) {
  return {
    id: r.id,
    name: r.name,
    domain: r.domain,
    account_type: r.account_type,
    needs_domain_review: r.needs_domain_review,
    owner_name: fullName(r.owner_first_name, r.owner_last_name),
    prospect_count: r.prospect_count,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// findAccounts — the single account matcher.
//
//   { accountId }            → that account (org-scoped, live) or none.
//   { domain }               → every live account whose normalised domain
//                              equals the normalised input.
//   { domain, companyName }  → as above; if the domain finds nothing, accounts
//                              whose name matches exactly (case-insensitive,
//                              trimmed) — the same name rule resolveAccountId
//                              uses, so a catchall placeholder is found here
//                              before a write would upgrade it.
//
// Returns { matchedBy, domain, accounts[], error? }. matchedBy is
// 'account_id' | 'domain' | 'name' | null. More than one account means the
// caller must ask which — we never pick.
// ─────────────────────────────────────────────────────────────────────────────
async function findAccounts({ orgId, accountId = null, domain = null, companyName = null, client = null }) {
  const exec = client || db;
  const baseSelect = `
    SELECT a.id, a.name, a.domain, a.account_type, a.needs_domain_review,
           u.first_name AS owner_first_name, u.last_name AS owner_last_name,
           (SELECT COUNT(*)::int FROM prospects p
             WHERE p.account_id = a.id AND p.deleted_at IS NULL) AS prospect_count
      FROM accounts a
      LEFT JOIN users u ON u.id = a.owner_id`;

  if (accountId) {
    const r = await exec.query(
      `${baseSelect} WHERE a.id = $1 AND a.org_id = $2 AND a.deleted_at IS NULL`,
      [accountId, orgId]
    );
    return { matchedBy: r.rows.length ? 'account_id' : null, domain: null, accounts: r.rows };
  }

  const norm = domain ? normalizeDomain(domain) : null;
  if (domain && !norm) {
    return {
      matchedBy: null, domain: null, accounts: [],
      error: `"${domain}" is not a usable company domain (it may be a personal email host, a LinkedIn URL, an IP, or have no TLD). Pass the company's website domain, e.g. acme.com.`,
    };
  }

  if (norm) {
    const r = await exec.query(
      `${baseSelect}
        WHERE a.org_id = $1 AND a.deleted_at IS NULL
          AND a.domain IS NOT NULL AND ${STORED_DOMAIN_SQL('a')} = $2
        ORDER BY a.id ASC`,
      [orgId, norm]
    );
    if (r.rows.length) return { matchedBy: 'domain', domain: norm, accounts: r.rows };
  }

  const name = typeof companyName === 'string' ? companyName.trim() : '';
  if (name) {
    const r = await exec.query(
      `${baseSelect}
        WHERE a.org_id = $1 AND a.deleted_at IS NULL
          AND LOWER(TRIM(a.name)) = LOWER($2)
        ORDER BY a.id ASC`,
      [orgId, name]
    );
    if (r.rows.length) return { matchedBy: 'name', domain: norm, accounts: r.rows };
  }

  return { matchedBy: null, domain: norm, accounts: [] };
}

// The run id is only the grouping key; each run already nests its own rows.
function withoutRunId(row) {
  const out = { ...row };
  delete out.account_research_id;
  return out;
}

// ── Research for one account: approved + pending runs with sources/signals ──
async function loadAccountResearch(orgId, accountId, exec = db) {
  const runs = (await exec.query(
    `SELECT ar.id, ar.status, ar.brief, ar.created_at, ar.mcp_client,
            ar.reviewed_at, ar.review_reason,
            cu.first_name AS created_first, cu.last_name AS created_last,
            ru.first_name AS reviewed_first, ru.last_name AS reviewed_last
       FROM account_research ar
       LEFT JOIN users cu ON cu.id = ar.created_by
       LEFT JOIN users ru ON ru.id = ar.reviewed_by
      WHERE ar.org_id = $1 AND ar.account_id = $2
        AND ar.status IN ('approved','ready_for_review')`,
    [orgId, accountId]
  )).rows;

  const counts = (await exec.query(
    `SELECT status, COUNT(*)::int AS n FROM account_research
      WHERE org_id = $1 AND account_id = $2 GROUP BY status`,
    [orgId, accountId]
  )).rows.reduce((acc, r) => { acc[r.status] = r.n; return acc; }, {});

  const runIds = runs.map(r => r.id);
  let sources = [];
  let signals = [];
  if (runIds.length) {
    sources = (await exec.query(
      `SELECT id, account_research_id, url, title, publisher, published_at,
              excerpt, source_type
         FROM research_sources
        WHERE org_id = $1 AND account_research_id = ANY($2::int[])
        ORDER BY id`,
      [orgId, runIds]
    )).rows;
    signals = (await exec.query(
      `SELECT account_research_id, key, label, value, observed_at, confidence,
              source_id, publish_outcome, publish_reason
         FROM account_research_signals
        WHERE org_id = $1 AND account_research_id = ANY($2::int[])
        ORDER BY id`,
      [orgId, runIds]
    )).rows;
  }

  const shapeRun = (run) => {
    if (!run) return null;
    return {
      id: run.id,
      status: run.status,
      brief: run.brief,
      created_at: run.created_at,
      created_by: fullName(run.created_first, run.created_last),
      mcp_client: run.mcp_client,
      reviewed_at: run.reviewed_at,
      reviewed_by: fullName(run.reviewed_first, run.reviewed_last),
      sources: sources.filter(s => s.account_research_id === run.id).map(withoutRunId),
      signals: signals.filter(s => s.account_research_id === run.id).map(withoutRunId),
    };
  };

  return {
    approved: shapeRun(runs.find(r => r.status === 'approved')),
    pending:  shapeRun(runs.find(r => r.status === 'ready_for_review')),
    history:  { rejected: counts.rejected || 0, superseded: counts.superseded || 0 },
  };
}

// ── Published account signals, with the research source when there is one ──
async function loadPublishedSignals(orgId, accountId) {
  const sigs = await SignalService.readByEntity({ orgId, entityType: 'account', entityId: accountId });
  if (!sigs.length) return [];
  const keys = sigs.map(s => s.key);
  const [defs, srcRows] = await Promise.all([
    SignalRegistryService.getDefsByKeys({ orgId, keys }),
    db.query(
      `SELECT es.key, rs.id AS source_id, rs.url, rs.title
         FROM entity_signals es
         JOIN research_sources rs ON rs.id = es.source_id
        WHERE es.org_id = $1 AND es.entity_type = 'account' AND es.entity_id = $2`,
      [orgId, accountId]
    ),
  ]);
  const srcByKey = new Map(srcRows.rows.map(r => [r.key, r]));
  return sigs.map(s => {
    const def = defs.get(s.key) || null;
    const src = srcByKey.get(s.key) || null;
    return {
      key: s.key,
      label: def?.label || s.key,
      catalogued: !!def,
      value: s.value,
      // Past the catalog TTL the value is withheld as unknown; the last-seen
      // value is still useful context for Claude's research.
      state: s.state,
      stale_value: s.state === 'unknown' ? s.staleValue : undefined,
      source: s.source,
      observed_at: s.observedAt,
      confidence: s.confidence,
      research_source: src ? { id: src.source_id, url: src.url, title: src.title } : null,
    };
  });
}

// ─────────────────────────────────────────────────────────────────────────────
// getAccountContext
// ─────────────────────────────────────────────────────────────────────────────
async function getAccountContext({ actor, accountId = null, domain = null, companyName = null }) {
  const orgId = actor.orgId;
  const match = await findAccounts({ orgId, accountId, domain, companyName });
  if (match.error) return { ok: false, message: match.error };

  if (match.accounts.length === 0) {
    // A domain miss alone doesn't make the company new: placeholder accounts
    // created from a name (needs_domain_review) carry no usable domain, so
    // only the name finds them — and the first write would then upgrade the
    // placeholder, prospects and all. Seen live on Breezeway (2026-12-07):
    // "new to GoWarm" while its CEO had been contacted a week earlier.
    const nameChecked = !!(typeof companyName === 'string' && companyName.trim());
    let note;
    if (accountId) {
      note = `Account ${accountId} was not found in your org.`;
    } else if (!nameChecked) {
      note = `No account has the domain ${match.domain}. That does not mean the company is new: accounts created from a ` +
             `name only have no domain yet. Call get_account_context again with company_name before treating it as new.`;
    } else {
      note = 'No account in GoWarm matches this domain or name. It is new to GoWarm; upsert_account_research will create the account.';
    }
    return {
      ok: true,
      found: false,
      matched_by: null,
      domain: match.domain,
      name_checked: accountId ? undefined : nameChecked,
      note,
      // Prospects can exist without an account link; still check them so the
      // rep doesn't re-approach someone already contacted.
      prospects: match.domain ? await loadProspects({ orgId, accountId: null, domain: match.domain }) : [],
    };
  }

  if (match.accounts.length > 1) {
    return {
      ok: true,
      found: false,
      ambiguous: true,
      matched_by: match.matchedBy,
      domain: match.domain,
      note: `${match.accounts.length} accounts match. Call get_account_context again with account_id set to the right one, and pass that account_id to upsert_account_research.`,
      candidates: match.accounts.map(accountCandidate),
    };
  }

  const acc = (await db.query(
    `SELECT a.id, a.name, a.domain, a.industry, a.size, a.location, a.description,
            a.account_type, a.account_disposition, a.account_revisit_date,
            a.linkedin_company_url, a.needs_domain_review,
            a.research_notes, a.research_updated_at,
            a.research_meta->'ai_research'->>'provider' AS research_provider,
            u.id AS owner_id, u.first_name AS owner_first_name, u.last_name AS owner_last_name
       FROM accounts a
       LEFT JOIN users u ON u.id = a.owner_id
      WHERE a.id = $1 AND a.org_id = $2 AND a.deleted_at IS NULL`,
    [match.accounts[0].id, orgId]
  )).rows[0];

  const accDomain = normalizeDomain(acc.domain);
  const [research, publishedSignals, prospects, contacts, deals] = await Promise.all([
    loadAccountResearch(orgId, acc.id),
    loadPublishedSignals(orgId, acc.id),
    loadProspects({ orgId, accountId: acc.id, domain: accDomain, actorUserId: actor.userId }),
    db.query(
      `SELECT id, first_name, last_name, title, email, linkedin_url, role_type,
              engagement_level, last_contact_date
         FROM contacts
        WHERE account_id = $1 AND org_id = $2 AND deleted_at IS NULL
        ORDER BY last_contact_date DESC NULLS LAST
        LIMIT ${CONTACT_LIMIT}`,
      [acc.id, orgId]
    ),
    db.query(
      `SELECT d.id, d.name, d.stage, ds.name AS stage_name, ds.is_terminal, d.value,
              u.first_name AS owner_first_name, u.last_name AS owner_last_name, d.created_at
         FROM deals d
         LEFT JOIN pipeline_stages ds ON ds.org_id = d.org_id AND ds.pipeline = 'sales' AND ds.key = d.stage
         LEFT JOIN users u ON u.id = d.owner_id
        WHERE d.account_id = $1 AND d.org_id = $2
        ORDER BY d.created_at DESC
        LIMIT ${DEAL_LIMIT}`,
      [acc.id, orgId]
    ),
  ]);

  return {
    ok: true,
    found: true,
    matched_by: match.matchedBy,
    account: {
      id: acc.id,
      name: acc.name,
      domain: acc.domain,
      industry: acc.industry,
      size: acc.size,
      location: acc.location,
      description: clip(acc.description, 2000),
      account_type: acc.account_type,             // none | target | customer | churned
      account_disposition: acc.account_disposition,
      account_revisit_date: acc.account_revisit_date,
      linkedin_company_url: acc.linkedin_company_url,
      needs_domain_review: acc.needs_domain_review,
      owner: acc.owner_id ? { id: acc.owner_id, name: fullName(acc.owner_first_name, acc.owner_last_name) } : null,
    },
    research: {
      approved: research.approved,
      pending: research.pending,
      history: research.history,
      // accounts.research_notes: the approved Claude brief once approved
      // (copied there on approval), otherwise older server-side research.
      account_notes: acc.research_notes ? {
        text: clip(acc.research_notes, LEGACY_NOTES_CLIP),
        updated_at: acc.research_updated_at,
        provider: acc.research_provider || null,
      } : null,
      note: research.pending
        ? 'A research run is already waiting for review. Saving a new one replaces it (the waiting run is marked superseded).'
        : null,
    },
    published_signals: publishedSignals,
    prospects,
    contacts: contacts.rows.map(c => ({
      id: c.id,
      name: fullName(c.first_name, c.last_name),
      title: c.title,
      email: c.email,
      linkedin_url: c.linkedin_url,
      role_type: c.role_type,
      engagement_level: c.engagement_level,
      last_contact_date: c.last_contact_date,
    })),
    deals: deals.rows.map(d => ({
      id: d.id,
      name: d.name,
      stage: d.stage_name || d.stage,
      closed: d.is_terminal === true,
      value: d.value,
      owner_name: fullName(d.owner_first_name, d.owner_last_name),
      created_at: d.created_at,
    })),
  };
}

// Prospects at the account (any owner), plus unlinked prospects carrying the
// same company domain. "contacted" = anything already went out: the outreach
// counters, or a sent/completed/replied sequence step.
async function loadProspects({ orgId, accountId, domain, actorUserId = null }) {
  if (!accountId && !domain) return [];
  const params = [orgId];
  const where = [];
  if (accountId) { params.push(accountId); where.push(`p.account_id = $${params.length}`); }
  if (domain)    { params.push(domain);    where.push(`(p.account_id IS NULL AND LOWER(p.company_domain) = $${params.length})`); }

  const rows = (await db.query(
    `SELECT p.id, p.first_name, p.last_name, p.title, p.email, p.linkedin_url,
            p.linkedin_status, p.linkedin_search_url, p.approach_role,
            p.stage, p.account_id, p.owner_id,
            u.first_name AS owner_first_name, u.last_name AS owner_last_name,
            p.campaign_id, c.name AS campaign_name,
            p.created_via, p.research_status, p.research_review_outcome,
            p.last_outreach_at, p.last_response_at, p.outreach_count, p.response_count,
            p.disqualified_reason_code, p.revisit_disposition, p.revisit_date,
            (p.agent_drafts IS NOT NULL AND p.agent_drafts <> '{}'::jsonb) AS has_agent_drafts,
            en.sequence_id, en.sequence_name, en.status AS enrollment_status, en.current_step,
            st.sent_steps, st.pending_steps, st.last_fired_at
       FROM prospects p
       LEFT JOIN users u ON u.id = p.owner_id
       LEFT JOIN prospecting_campaigns c ON c.id = p.campaign_id
       LEFT JOIN LATERAL (
         SELECT se.sequence_id, s.name AS sequence_name, se.status, se.current_step
           FROM sequence_enrollments se
           JOIN sequences s ON s.id = se.sequence_id
          WHERE se.prospect_id = p.id AND se.org_id = p.org_id
          ORDER BY (se.status IN ('active','paused')) DESC, se.enrolled_at DESC
          LIMIT 1
       ) en ON TRUE
       LEFT JOIN LATERAL (
         SELECT COUNT(*) FILTER (WHERE l.status IN ('sent','completed','replied'))::int AS sent_steps,
                COUNT(*) FILTER (WHERE l.status IN ('draft','scheduled','sending'))::int AS pending_steps,
                MAX(l.fired_at) AS last_fired_at
           FROM sequence_step_logs l
          WHERE l.prospect_id = p.id AND l.org_id = p.org_id
       ) st ON TRUE
      WHERE p.org_id = $1 AND p.deleted_at IS NULL AND (${where.join(' OR ')})
      ORDER BY p.updated_at DESC
      LIMIT ${PROSPECT_LIMIT}`,
    params
  )).rows;

  return rows.map(r => ({
    id: r.id,
    name: fullName(r.first_name, r.last_name),
    title: r.title,
    email: r.email,
    linkedin_url: r.linkedin_url,
    linkedin_status: r.linkedin_status,
    linkedin_search_url: r.linkedin_search_url,
    approach_role: r.approach_role,
    stage: r.stage,
    linked_to_account: r.account_id != null,
    owner: { id: r.owner_id, name: fullName(r.owner_first_name, r.owner_last_name), is_you: actorUserId != null && r.owner_id === actorUserId },
    campaign: r.campaign_id ? { id: r.campaign_id, name: r.campaign_name } : null,
    created_via: r.created_via,
    research_status: r.research_status,
    research_review_outcome: r.research_review_outcome,
    contacted: (r.outreach_count || 0) > 0 || r.last_outreach_at != null || (r.sent_steps || 0) > 0,
    last_outreach_at: r.last_outreach_at || r.last_fired_at || null,
    last_response_at: r.last_response_at,
    outreach_count: r.outreach_count,
    response_count: r.response_count,
    pending_steps: r.pending_steps || 0,
    enrollment: r.sequence_id ? {
      sequence_id: r.sequence_id, sequence_name: r.sequence_name,
      status: r.enrollment_status, current_step: r.current_step,
    } : null,
    has_agent_drafts: r.has_agent_drafts,
    disqualified_reason_code: r.disqualified_reason_code,
    revisit_disposition: r.revisit_disposition,
    revisit_date: r.revisit_date,
  }));
}

// ─────────────────────────────────────────────────────────────────────────────
// loadRules — the one place drafting rules are resolved, so what
// get_drafting_rules REPORTS and what save_prospect_drafts ENFORCES can't drift.
//
// Org rules with the campaign override and the rep's own layer applied by
// SkillContextService.buildOrgContext — the same cascade the server-side
// outreach skill uses, so Claude and the skill write to one set of rules.
// clientRun mirrors buildProspectSkillContext: a campaign whose pinned sender
// belongs to a client suppresses the rep's own additions.
//
// checkAccess=false is for drafting on the actor's OWN prospect: the
// prospect's campaign override applies whoever owns the campaign.
// ─────────────────────────────────────────────────────────────────────────────
async function loadRules({ actor, campaignId = null, subordinateIds = [], checkAccess = true }) {
  const orgId = actor.orgId;

  const orgRow = (await db.query(`SELECT settings FROM organizations WHERE id = $1`, [orgId])).rows[0];
  const orgConfig = orgRow?.settings?.prospecting_config || null;

  let campaign = null;
  let campaignConfig = null;
  let campaignSender = null;
  if (campaignId) {
    const cr = await db.query(
      `SELECT id, name, status, owner_id, prospecting_config_override, sender_account_ids
         FROM prospecting_campaigns WHERE id = $1 AND org_id = $2`,
      [campaignId, orgId]
    );
    campaign = cr.rows[0] || null;
    if (!campaign) return { ok: false, message: `Campaign ${campaignId} not found.` };
    if (checkAccess) {
      const access = await CampaignAccess.canAccessCampaign(
        { userId: actor.userId, orgId, subordinateIds }, campaign
      );
      if (!access.allowed) return { ok: false, message: access.reason };
    }
    campaignConfig = campaign.prospecting_config_override || null;
    const senderIds = Array.isArray(campaign.sender_account_ids) ? campaign.sender_account_ids : [];
    if (senderIds.length) {
      campaignSender = (await db.query(
        `SELECT id, email, label, display_name, signature, linkedin_signature, client_id, user_id
           FROM prospecting_sender_accounts
          WHERE id = ANY($1::int[]) AND org_id = $2 AND is_active = true
          ORDER BY id ASC LIMIT 1`,
        [senderIds, orgId]
      )).rows[0] || null;
    }
  }

  const [upRes, userRes, compRes, catalog] = await Promise.all([
    db.query(`SELECT preferences FROM user_preferences WHERE user_id = $1 AND org_id = $2`, [actor.userId, orgId]),
    db.query(`SELECT id, first_name, last_name, email, department FROM users WHERE id = $1`, [actor.userId]),
    db.query(`SELECT name FROM competitors WHERE org_id = $1 ORDER BY name`, [orgId]),
    SignalRegistryService.listDefs({ orgId }),
  ]);
  const userConfig = upRes.rows[0]?.preferences?.prospecting_config || null;

  const oc = SkillContextService.buildOrgContext({
    orgConfig,
    campaignConfig,
    userConfig,
    repUser: userRes.rows[0] || null,
    competitors: compRes.rows,
    campaignSender,
    userSender: null,   // the sender is chosen when the step fires; not needed for rules
    clientRun: !!(campaignSender && campaignSender.client_id),
    campaignId: campaign?.id || null,
    userId: actor.userId,
  });

  // Post-accept length for Claude's drafts: the ORG override stored under
  // outreach_caps.linkedin.post_accept (the key the admin screen writes), else
  // the validator's built-in post-accept cap (1000, also the SKILL.md cap).
  // Org only, as agreed — like the connection-note limit. Campaign and rep
  // post-accept overrides still apply to the server-side skill, not to Claude.
  const orgPostAccept = Number(orgConfig?.outreach_caps?.linkedin?.post_accept);
  const postAcceptMax = Number.isFinite(orgPostAccept) && orgPostAccept > 0
    ? Math.floor(orgPostAccept)
    : OutreachValidator.LINKEDIN_CAPS.post_accept;

  const connectionNoteMax = resolveConnectionNoteMax(orgConfig);

  return {
    ok: true,
    campaign,
    oc,
    catalog,
    connectionNoteMax,
    postAcceptMax,
    bannedExtra: oc.guardrails_extra.banned_phrasings,
    requiredDisclaimers: oc.guardrails_extra.required_disclaimers,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// getDraftingRules — loadRules, shaped for Claude.
// ─────────────────────────────────────────────────────────────────────────────
async function getDraftingRules({ actor, campaignId = null, subordinateIds = [] }) {
  const r = await loadRules({ actor, campaignId, subordinateIds });
  if (!r.ok) return r;
  const { campaign, oc, catalog, connectionNoteMax, postAcceptMax } = r;

  return {
    ok: true,
    campaign: campaign ? { id: campaign.id, name: campaign.name, status: campaign.status } : null,
    drafting: {
      intents: DRAFT_INTENTS,
      connection_request: {
        max_chars: connectionNoteMax,
        note: `Hard limit ${connectionNoteMax} characters including spaces (org setting; default ${DEFAULT_CONNECTION_NOTE_MAX}, ceiling ${MAX_CONNECTION_NOTE_MAX}). ` +
          'No signature is added to connection notes; do not sign off with your name.',
      },
      post_accept_message: {
        max_chars: postAcceptMax,
        note: `Hard limit ${postAcceptMax} characters (org setting; default ${OutreachValidator.LINKEDIN_CAPS.post_accept}). ` +
          "Sent after they accept. GoWarm appends the sender's LinkedIn signature automatically — do not add a sign-off or name.",
      },
      merge_tokens: 'Not allowed. Write the final text for this person; anything in {{double braces}} is refused.',
      banned_phrases: [...new Set([...OutreachValidator.UNIVERSAL_BANNED, ...oc.guardrails_extra.banned_phrasings])],
      banned_activity_references: OutreachValidator.ACTIVITY_SURVEILLANCE,
      activity_rule: 'Never refer to the person\'s LinkedIn likes, reactions or comments, and never reuse ' +
        `${OutreachValidator.ACTIVITY_RUN_WORDS}+ words in a row from them.`,
      required_disclaimers: oc.guardrails_extra.required_disclaimers,
      all_saved_as_draft: 'Everything you save is a draft. A person approves account research, prospect research and each message in GoWarm before anything is sent.',
    },
    positioning: {
      rep_name: oc.rep?.name || null,
      pitch: oc.pitch || null,
      products: oc.products,
      value_props: oc.value_props,
      target_personas: oc.target_personas,
      case_studies: oc.case_study_summaries,
      competitors: oc.competitors,
      voice: oc.voice,
      hook_preferences: oc.hook_preferences,
    },
    research: {
      brief_max_chars: BRIEF_MAX_CHARS,
      approach_roles: APPROACH_ROLES,
      linkedin_status: {
        verified: "You found the person's own LinkedIn profile: pass linkedin_url as https://www.linkedin.com/in/<slug>.",
        search: 'You could not confirm the profile: pass linkedin_search_url instead. These prospects cannot be added to a campaign until verified.',
      },
      sources: {
        required: 'Every signal must cite one of the sources saved in the same call.',
        source_types: SOURCE_TYPES,
        url: 'http(s) only, max 2000 characters.',
        excerpt_max_chars: EXCERPT_MAX_CHARS,
        excerpt_rule: 'A short excerpt in your own words or a brief quote — never paste paragraphs.',
      },
      signals: {
        key_format: String(SIGNAL_KEY_RE),
        prefer_catalog: 'Use a catalog key when one fits, with a value of its value_shape — only catalogued signals can drive campaign targeting. ' +
          'Otherwise use your own snake_case key plus a label; it still shows to reps in the Work panel.',
        held_until_approved: 'Signals are held with the research run and published to the account only when a person approves the account research.',
        catalog: catalog.map(d => ({
          key: d.key,
          label: d.label,
          description: d.description,
          scope: d.scope,                       // company | target_role
          predicate_type: d.predicateType,
          value_shape: VALUE_SHAPES[d.predicateType] || null,
          ttl_days: d.ttlDays,
        })),
      },
    },
  };
}

// ═════════════════════════════════════════════════════════════════════════════
// WRITES
// ═════════════════════════════════════════════════════════════════════════════

function fail(message, extra = {}) {
  return { ok: false, message, ...extra };
}

function candidatesText(accounts) {
  return accounts.map(a => `#${a.id} ${a.name} (${a.domain || 'no domain'})`).join('; ');
}

// ─────────────────────────────────────────────────────────────────────────────
// resolveAccountForWrite — the write-side twin of findAccounts. Same matcher,
// so a company get_account_context said exists is the one we write to.
//
//   account_id given        → that account.
//   one domain match        → it.
//   several matches         → refuse and list them (Claude passes account_id).
//   name-only match that is a catchall placeholder (no real domain yet)
//                           → resolveAccountId upgrades it to the real domain,
//                             exactly as the CSV importer does.
//   name-only match with a DIFFERENT real domain
//                           → refuse: two companies can share a name; Claude
//                             passes account_id if it really is the same one.
//   no match                → create via resolveAccountId (company_name
//                             required, so the account isn't named "acme.com").
// ─────────────────────────────────────────────────────────────────────────────
async function resolveAccountForWrite({ client, actor, accountId, domain, companyName }) {
  const orgId = actor.orgId;
  if (!accountId && !domain) return fail("Pass the company's domain (e.g. smartling.com) or account_id.");

  const m = await findAccounts({ orgId, accountId, domain, companyName, client });
  if (m.error) return fail(m.error);

  if (accountId) {
    if (!m.accounts.length) return fail(`Account ${accountId} was not found in your org.`);
    return { ok: true, accountId: m.accounts[0].id, status: 'account_id' };
  }
  if (m.accounts.length > 1) {
    return fail(`${m.accounts.length} accounts match: ${candidatesText(m.accounts)}. Pass account_id for the right one.`,
      { candidates: m.accounts.map(accountCandidate) });
  }
  if (m.accounts.length === 1) {
    const a = m.accounts[0];
    if (m.matchedBy === 'domain') return { ok: true, accountId: a.id, status: 'matched_by_domain' };
    // Matched by name only.
    if (a.needs_domain_review === true) {
      const r = await resolveAccountId({
        client, orgId, ownerId: actor.userId, accountId: null,
        companyName: a.name, companyDomain: m.domain,
      });
      return { ok: true, accountId: r.accountId, status: r.status };   // 'upgraded_catchall'
    }
    return fail(
      `An account named "${a.name}" exists (#${a.id}) with domain ${a.domain}, not ${m.domain}. ` +
      `If it is the same company, pass account_id ${a.id}; otherwise check the domain.`,
      { candidates: [accountCandidate(a)] }
    );
  }
  const name = typeof companyName === 'string' ? companyName.trim() : '';
  if (!name) {
    return fail(`No account matches ${m.domain}. Pass company_name so GoWarm can create the account.`);
  }
  const r = await resolveAccountId({
    client, orgId, ownerId: actor.userId, accountId: null,
    companyName: name, companyDomain: m.domain,
  });
  if (!r.accountId) return fail(`Could not create an account for ${m.domain}.`);
  return { ok: true, accountId: r.accountId, status: r.status, created: r.status === 'created_real_domain' };
}

async function insertSources(client, { orgId, userId, mcpClient, accountResearchId = null, accountId = null, prospectId = null, sources }) {
  const byRef = new Map();
  for (const s of sources) {
    const r = await client.query(
      `INSERT INTO research_sources
         (org_id, account_research_id, account_id, prospect_id, url, title, publisher,
          published_at, excerpt, source_type, retrieved_at, created_by, mcp_client)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8::date,$9,$10,$11::timestamptz,$12,$13)
       RETURNING id`,
      [orgId, accountResearchId, accountId, prospectId, s.url, s.title, s.publisher,
       s.published_at, s.excerpt, s.source_type, s.retrieved_at, userId, mcpClient]
    );
    byRef.set(s.ref, r.rows[0].id);
  }
  return byRef;
}

async function withTransaction(fn) {
  const client = await db.pool.connect();
  try {
    await client.query('BEGIN');
    const out = await fn(client);
    if (out && out.ok === false) await client.query('ROLLBACK');
    else await client.query('COMMIT');
    return out;
  } catch (err) {
    await client.query('ROLLBACK').catch(() => {});
    throw err;
  } finally {
    client.release();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// saveAccountResearch
// ─────────────────────────────────────────────────────────────────────────────
async function saveAccountResearch({ actor, mcpClient = null, accountId = null, domain = null, companyName = null,
                                     brief, sources, signals }) {
  const orgId = actor.orgId;

  // Catalog lookup first: a catalogued key's value must fit its predicate type.
  const keys = Array.isArray(signals)
    ? [...new Set(signals.map(s => (s && typeof s.key === 'string' ? s.key.trim() : '')).filter(Boolean))]
    : [];
  const catalog = keys.length ? await SignalRegistryService.getDefsByKeys({ orgId, keys }) : new Map();
  const chk = checks.checkAccountResearch({ brief, sources, signals }, catalog);
  if (!chk.ok) return fail('The research was not saved. Fix these and call again:', { errors: chk.errors });
  const input = chk.value;

  return withTransaction(async (client) => {
    const acc = await resolveAccountForWrite({ client, actor, accountId, domain, companyName });
    if (!acc.ok) return acc;

    // One writer per account at a time: two saves can't both find "no pending
    // run" and race into the one-pending unique index.
    await client.query(`SELECT id FROM accounts WHERE id = $1 AND org_id = $2 FOR UPDATE`, [acc.accountId, orgId]);

    const prev = (await client.query(
      `SELECT id FROM account_research
        WHERE org_id = $1 AND account_id = $2 AND status = 'ready_for_review'`,
      [orgId, acc.accountId]
    )).rows[0] || null;
    if (prev) {
      await client.query(
        `UPDATE account_research SET status = 'superseded', superseded_at = now() WHERE id = $1`,
        [prev.id]
      );
      await client.query(
        `UPDATE account_research_signals SET publish_outcome = 'discarded'
          WHERE account_research_id = $1 AND publish_outcome = 'pending'`,
        [prev.id]
      );
    }

    const run = (await client.query(
      `INSERT INTO account_research (org_id, account_id, brief, status, created_by, mcp_client)
       VALUES ($1, $2, $3, 'ready_for_review', $4, $5)
       RETURNING id, created_at`,
      [orgId, acc.accountId, input.brief, actor.userId, mcpClient]
    )).rows[0];
    if (prev) {
      await client.query(`UPDATE account_research SET superseded_by_id = $1 WHERE id = $2`, [run.id, prev.id]);
    }

    const sourceIds = await insertSources(client, {
      orgId, userId: actor.userId, mcpClient,
      accountResearchId: run.id, accountId: acc.accountId, sources: input.sources,
    });

    for (const sig of input.signals) {
      await client.query(
        `INSERT INTO account_research_signals
           (org_id, account_research_id, account_id, key, label, value, observed_at, confidence, source_id)
         VALUES ($1,$2,$3,$4,$5,$6::jsonb,COALESCE($7::timestamptz, now()),$8,$9)`,
        [orgId, run.id, acc.accountId, sig.key, sig.label, JSON.stringify(sig.value),
         sig.observed_at, sig.confidence, sourceIds.get(sig.source_ref)]
      );
    }

    const acct = (await client.query(`SELECT id, name, domain FROM accounts WHERE id = $1`, [acc.accountId])).rows[0];
    return {
      ok: true,
      account_research_id: run.id,
      status: 'ready_for_review',
      account: { id: acct.id, name: acct.name, domain: acct.domain, resolution: acc.status },
      superseded_research_id: prev ? prev.id : null,
      sources: input.sources.map(s => ({ ref: s.ref, id: sourceIds.get(s.ref), url: s.url })),
      signals_held: input.signals.length,
      next: 'Saved as a draft for review. The signals are held and published to the account only when a person approves this research in GoWarm.',
    };
  });
}

// ─────────────────────────────────────────────────────────────────────────────
// upsertProspect
//
// Match order: LinkedIn slug (verified profiles only), then email. Same slug
// rule as the prospects routes; same oldest-first tie-break.
//
// On a match the rep's data wins: name, title, email and LinkedIn URL are only
// filled where blank. The agent's own fields (approach_role, linkedin_status,
// linkedin_search_url) are updated while its research is not yet approved;
// linkedin_status only ever moves search → verified, never back.
//
// Research (research_notes + sources) goes into the 2026_147 columns as
// 'ready_for_review' with research_flag_source 'agent', so the existing
// Research Queue and approve/reject handle it. It is NOT saved when:
//   - the research was already approved          (agreed: refuse re-research)
//   - the prospect is past target/research
//   - the server is researching it right now     (its result would overwrite)
//   - the agent's per-user pending cap is full   (ResearchPipeline.agentRoom)
// A queued server run is taken over (cleared), so no server AI runs for it.
// New prospects need research, so those four refusals refuse the create.
// ─────────────────────────────────────────────────────────────────────────────
async function upsertProspect({ actor, mcpClient = null, accountId = null, domain = null, companyName = null, ...fields }) {
  const orgId = actor.orgId;
  const chk = checks.checkProspect(fields);
  if (!chk.ok) return fail('The prospect was not saved. Fix these and call again:', { errors: chk.errors });
  const v = chk.value;

  // ── match ──
  let match = null;
  let matchedBy = null;
  if (v.slug) {
    const r = await db.query(
      `SELECT * FROM prospects
        WHERE org_id = $1 AND deleted_at IS NULL AND linkedin_url IS NOT NULL
          AND LOWER(REGEXP_REPLACE(linkedin_url, '.*/in/([^/?#]+).*', '\\1')) = $2
        ORDER BY id ASC LIMIT 1`,
      [orgId, v.slug]
    );
    if (r.rows.length) { match = r.rows[0]; matchedBy = 'linkedin_url'; }
  }
  if (!match && v.email) {
    const r = await db.query(
      `SELECT * FROM prospects
        WHERE org_id = $1 AND deleted_at IS NULL AND LOWER(email) = $2
        ORDER BY id ASC LIMIT 1`,
      [orgId, v.email]
    );
    if (r.rows.length) { match = r.rows[0]; matchedBy = 'email'; }
  }

  const room = await ResearchPipeline.agentRoom(orgId, actor.userId);
  const now = new Date().toISOString();

  if (!match) {
    // ── create ──
    const missing = [];
    if (!v.first_name) missing.push('first_name');
    if (!v.last_name) missing.push('last_name');
    if (!v.research_notes) missing.push('research_notes (why this person, and the angle)');
    if (!v.sources.length) missing.push('sources (at least one)');
    if (missing.length) {
      return fail(`New prospect not created — required: ${missing.join(', ')}.`);
    }
    if (room.room <= 0) {
      return fail(
        `Not created: you already have ${room.pending} prospects from Claude waiting for review (limit ${room.cap}). ` +
        'Ask the rep to review some in GoWarm first.',
        { agent_cap: room }
      );
    }

    const out = await withTransaction(async (client) => {
      const acc = await resolveAccountForWrite({ client, actor, accountId, domain, companyName });
      if (!acc.ok) return acc;
      const acct = (await client.query(`SELECT id, name, domain FROM accounts WHERE id = $1`, [acc.accountId])).rows[0];
      const pb = (await client.query(
        `SELECT id FROM playbooks WHERE org_id = $1 AND type = 'prospecting' AND is_default = TRUE LIMIT 1`,
        [orgId]
      )).rows[0];

      const ins = (await client.query(
        `INSERT INTO prospects (
           org_id, owner_id, created_by, first_name, last_name, email, linkedin_url, title,
           company_name, company_domain, account_id, source, playbook_id, tags,
           stage, stage_changed_at, created_via,
           linkedin_status, linkedin_search_url, approach_role
         ) VALUES (
           $1, $2, $2, $3, $4, $5, $6, $7,
           $8, $9, $10, 'agent_research', $11, '[]'::jsonb,
           'target', CURRENT_TIMESTAMP, 'agent',
           $12, $13, $14
         ) RETURNING id`,
        [orgId, actor.userId, v.first_name, v.last_name, v.email, v.linkedin_url, v.title,
         acct.name, acct.domain, acct.id, pb ? pb.id : null,
         v.linkedin_status, v.linkedin_search_url, v.approach_role]
      )).rows[0];

      const sourceIds = await insertSources(client, {
        orgId, userId: actor.userId, mcpClient, accountId: acct.id, prospectId: ins.id, sources: v.sources,
      });
      await writeProspectResearch(client, {
        orgId, userId: actor.userId, mcpClient, prospectId: ins.id, notes: v.research_notes,
        sourceIds: [...sourceIds.values()], approachRole: v.approach_role, now,
      });
      return {
        ok: true,
        prospect_id: ins.id,
        created: true,
        matched_by: null,
        account: { id: acct.id, name: acct.name, domain: acct.domain, resolution: acc.status },
        research_saved: true,
        sources: v.sources.map(s => ({ ref: s.ref, id: sourceIds.get(s.ref), url: s.url })),
      };
    });
    if (out.ok) {
      await logProspectActivity(orgId, out.prospect_id, actor.userId, 'created', 'Prospect created by Claude (agent research)', { mcp_client: mcpClient });
      await logProspectActivity(orgId, out.prospect_id, actor.userId, 'research_completed', 'Research saved by Claude — waiting for review', { engine: 'claude_mcp', mcp_client: mcpClient });
      out.agent_cap = await ResearchPipeline.agentRoom(orgId, actor.userId);
      out.next = 'Waiting for review in the Research Queue. Save drafts with save_prospect_drafts.';
    }
    return out;
  }

  // ── matched ──
  if (match.owner_id !== actor.userId) {
    const o = (await db.query(`SELECT first_name, last_name FROM users WHERE id = $1`, [match.owner_id])).rows[0];
    return {
      ok: true,
      prospect_id: match.id,
      created: false,
      matched_by: matchedBy,
      owned_by_other: true,
      owner_name: o ? fullName(o.first_name, o.last_name) : null,
      changed: false,
      note: 'This person is already in GoWarm and owned by another rep. Nothing was changed; check with them before approaching.',
    };
  }

  // Why research can't be saved on this prospect, if it can't.
  let researchBlock = null;
  const willWriteResearch = !!v.research_notes;
  if (willWriteResearch) {
    if (match.research_review_outcome === 'approved') researchBlock = 'already_approved';
    else if (!PRE_OUTREACH_STAGES.includes(match.stage)) researchBlock = 'past_research_stage';
    else if (match.research_status === 'researching') researchBlock = 'server_research_running';
    else {
      const alreadyCounted = AGENT_PENDING_STATUSES.includes(match.research_status)
        && (match.created_via === 'agent' || match.research_flag_source === 'agent');
      if (!alreadyCounted && room.room <= 0) researchBlock = 'agent_cap_reached';
    }
  }
  const agentFieldsEditable = match.research_review_outcome !== 'approved';

  const out = await withTransaction(async (client) => {
    let acctId = match.account_id;
    let acct = null;
    if (!acctId && (accountId || domain)) {
      const acc = await resolveAccountForWrite({ client, actor, accountId, domain, companyName });
      if (!acc.ok) return acc;
      acctId = acc.accountId;
    }
    if (acctId) acct = (await client.query(`SELECT id, name, domain FROM accounts WHERE id = $1`, [acctId])).rows[0];

    // Email may already belong to someone else; don't create a second owner of it.
    let emailToFill = null;
    const conflicts = [];
    if (v.email && !match.email) {
      const dup = await client.query(
        `SELECT id FROM prospects WHERE org_id = $1 AND deleted_at IS NULL AND LOWER(email) = $2 AND id <> $3 LIMIT 1`,
        [orgId, v.email, match.id]
      );
      if (dup.rows.length) conflicts.push(`email ${v.email} belongs to prospect ${dup.rows[0].id}; not copied`);
      else emailToFill = v.email;
    }

    // linkedin_status only moves up: null → any, search → verified.
    let nextStatus = match.linkedin_status;
    if (!nextStatus) nextStatus = v.linkedin_status;
    else if (nextStatus === 'search' && v.linkedin_status === 'verified') nextStatus = 'verified';
    const fillLinkedinUrl = !match.linkedin_url && v.linkedin_status === 'verified' ? v.linkedin_url : null;

    const upd = (await client.query(
      `UPDATE prospects SET
         title               = COALESCE(NULLIF(title, ''), $3),
         email               = COALESCE(email, $4),
         linkedin_url        = COALESCE(linkedin_url, $5),
         account_id          = COALESCE(account_id, $6),
         company_name        = COALESCE(NULLIF(company_name, ''), $7),
         company_domain      = COALESCE(NULLIF(company_domain, ''), $8),
         linkedin_status     = $9,
         linkedin_search_url = CASE WHEN $12::boolean THEN COALESCE($10, linkedin_search_url)
                                    ELSE COALESCE(linkedin_search_url, $10) END,
         approach_role       = CASE WHEN $12::boolean THEN $11 ELSE COALESCE(approach_role, $11) END,
         updated_at          = CURRENT_TIMESTAMP
       WHERE id = $1 AND org_id = $2
       RETURNING *`,
      [match.id, orgId, v.title, emailToFill, fillLinkedinUrl, acct ? acct.id : null,
       acct ? acct.name : null, acct ? acct.domain : null, nextStatus,
       v.linkedin_search_url, v.approach_role, agentFieldsEditable]
    )).rows[0];

    let sources = [];
    if (willWriteResearch && !researchBlock) {
      // Re-research replaces this prospect's own earlier sources (never a
      // run's account sources).
      await client.query(
        `DELETE FROM research_sources WHERE org_id = $1 AND prospect_id = $2 AND account_research_id IS NULL`,
        [orgId, match.id]
      );
      const sourceIds = await insertSources(client, {
        orgId, userId: actor.userId, mcpClient, accountId: upd.account_id, prospectId: match.id, sources: v.sources,
      });
      await writeProspectResearch(client, {
        orgId, userId: actor.userId, mcpClient, prospectId: match.id, notes: v.research_notes,
        sourceIds: [...sourceIds.values()], approachRole: v.approach_role, now,
      });
      sources = v.sources.map(s => ({ ref: s.ref, id: sourceIds.get(s.ref), url: s.url }));
    }

    return {
      ok: true,
      prospect_id: match.id,
      created: false,
      matched_by: matchedBy,
      owned_by_other: false,
      account: acct ? { id: acct.id, name: acct.name, domain: acct.domain } : null,
      linkedin_status: upd.linkedin_status,
      approach_role: upd.approach_role,
      research_saved: willWriteResearch && !researchBlock,
      research_not_saved_reason: researchBlock,
      replaced_pending_research: willWriteResearch && !researchBlock && match.research_status === 'ready_for_review',
      conflicts,
      sources,
    };
  });

  if (out.ok && out.research_saved) {
    await logProspectActivity(orgId, match.id, actor.userId, 'research_completed', 'Research saved by Claude — waiting for review', { engine: 'claude_mcp', mcp_client: mcpClient });
  }
  if (out.ok && out.research_not_saved_reason) {
    out.note = {
      already_approved:        'Research on this prospect was already approved, so it was not replaced.',
      past_research_stage:     'This prospect is past the research stages, so research was not saved.',
      server_research_running: 'GoWarm is researching this prospect right now; try again in a few minutes.',
      agent_cap_reached:       `You already have ${room.pending} prospects from Claude waiting for review (limit ${room.cap}); research was not saved.`,
    }[out.research_not_saved_reason];
  }
  if (out.ok) out.agent_cap = await ResearchPipeline.agentRoom(orgId, actor.userId);
  return out;
}

// Same columns and shape the server research writes (ProspectResearchService),
// so the Research Queue renders Claude's research with no special case, and
// the approve route keeps notes_text when the reviewer adds none.
async function writeProspectResearch(client, { orgId, userId, mcpClient, prospectId, notes, sourceIds, approachRole, now }) {
  const meta = {
    provider: 'claude_mcp',
    model: null,
    generated_by_user_id: userId,
    generated_at: now,
    ai_research: {
      notes_text: notes,
      bullets: null,
      pitch_angle: null,
      provider: 'claude_mcp',
      model: null,
      trigger: 'agent',
      generated_by_user_id: userId,
      generated_at: now,
      mcp_client: mcpClient,
      approach_role: approachRole,
      source_ids: sourceIds,
    },
  };
  await client.query(
    `UPDATE prospects
        SET research_notes = $3,
            research_meta  = COALESCE(research_meta, '{}'::jsonb) || $4::jsonb,
            research_status = 'ready_for_review',
            research_flag_source = 'agent',
            research_flagged_by  = $5,
            research_flagged_at  = COALESCE(research_flagged_at, LOCALTIMESTAMP),
            research_completed_at = CURRENT_TIMESTAMP,
            research_next_attempt_at = NULL,
            research_last_error = NULL,
            research_review_outcome = NULL,
            research_review_reason  = NULL,
            research_reviewed_by    = NULL,
            research_reviewed_at    = NULL,
            updated_at = CURRENT_TIMESTAMP
      WHERE id = $1 AND org_id = $2`,
    [prospectId, orgId, notes, JSON.stringify(meta), userId]
  );
}

async function logProspectActivity(orgId, prospectId, userId, type, description, metadata) {
  try {
    await db.query(
      `INSERT INTO prospecting_activities (org_id, prospect_id, user_id, activity_type, description, metadata)
       VALUES ($1, $2, $3, $4, $5, $6::jsonb)`,
      [orgId, prospectId, userId, type, description, JSON.stringify(metadata || {})]
    );
  } catch (err) {
    console.warn(`[agent-research] activity log (${type}) failed:`, err.message);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// saveProspectDrafts
//
// Both drafts are required and replace any earlier ones. Refused once a
// LinkedIn connection/post-accept step for this prospect is already in the
// approval queue or sent — from then on the rep edits in GoWarm.
// Logs with no stored intent are counted too (the intent is inferred at send
// time), so an older queue row can't be silently overwritten.
// ─────────────────────────────────────────────────────────────────────────────
async function saveProspectDrafts({ actor, mcpClient = null, prospectId, connectionNote, followUp, rationale = null, sourceIds = [] }) {
  const orgId = actor.orgId;
  const p = (await db.query(
    `SELECT id, owner_id, account_id, campaign_id, stage FROM prospects
      WHERE id = $1 AND org_id = $2 AND deleted_at IS NULL`,
    [prospectId, orgId]
  )).rows[0];
  if (!p) return fail(`Prospect ${prospectId} was not found.`);
  if (p.owner_id !== actor.userId) return fail('This prospect is owned by another rep; only their own drafts can be saved.');

  const queued = (await db.query(
    `SELECT l.id, l.status, COALESCE(l.step_intent, ss.step_intent) AS intent
       FROM sequence_step_logs l
       JOIN sequence_steps ss ON ss.id = l.sequence_step_id
      WHERE l.org_id = $1 AND l.prospect_id = $2 AND l.channel = 'linkedin'
        AND l.status IN ('draft','scheduled','sending','sent','completed','replied')
        AND (COALESCE(l.step_intent, ss.step_intent) IS NULL
             OR COALESCE(l.step_intent, ss.step_intent) IN ('connection_request','post_accept_message'))`,
    [orgId, prospectId]
  )).rows;
  if (queued.length) {
    return fail(
      `A LinkedIn step for this prospect is already in the approval queue or sent (${queued.map(q => `${q.intent || 'linkedin'}: ${q.status}`).join(', ')}). ` +
      'Edit it in GoWarm instead.'
    );
  }

  // Sources a draft may cite: this prospect's own, or its account's pending /
  // approved research runs.
  const ids = Array.isArray(sourceIds) ? [...new Set(sourceIds.map(Number).filter(n => Number.isInteger(n) && n > 0))] : [];
  if (Array.isArray(sourceIds) && ids.length !== sourceIds.length) return fail('source_ids must be a list of source ids (numbers) from earlier calls.');
  if (ids.length) {
    const ok = (await db.query(
      `SELECT rs.id FROM research_sources rs
         LEFT JOIN account_research ar ON ar.id = rs.account_research_id
        WHERE rs.org_id = $1 AND rs.id = ANY($2::int[])
          AND (rs.prospect_id = $3
               OR (ar.account_id = $4 AND ar.status IN ('approved','ready_for_review')))`,
      [orgId, ids, prospectId, p.account_id]
    )).rows.map(r => r.id);
    const bad = ids.filter(id => !ok.includes(id));
    if (bad.length) return fail(`source_ids ${bad.join(', ')} are not sources for this prospect or its account's current research.`);
  }

  const rules = await loadRules({ actor, campaignId: p.campaign_id || null, checkAccess: false });
  if (!rules.ok) return fail(rules.message);
  const chk = checks.checkDrafts(
    { connection_note: connectionNote, follow_up: followUp, rationale },
    {
      connectionMax: rules.connectionNoteMax,
      postAcceptMax: rules.postAcceptMax,
      bannedExtra: rules.bannedExtra,
      requiredDisclaimers: rules.requiredDisclaimers,
    }
  );
  if (!chk.ok) {
    return fail('The drafts were not saved. Fix these and call again:', {
      errors: chk.errors,
      limits: { connection_note_max: rules.connectionNoteMax, follow_up_max: rules.postAcceptMax },
    });
  }

  const savedAt = new Date().toISOString();
  const entry = (body) => ({
    body,
    chars: body.length,
    rationale: chk.value.rationale,
    source_ids: ids,
    saved_at: savedAt,
    saved_by: actor.userId,
    mcp_client: mcpClient,
  });
  const drafts = {
    connection_request: entry(chk.value.connection_note),
    post_accept_message: entry(chk.value.follow_up),
  };
  await db.query(
    `UPDATE prospects SET agent_drafts = $3::jsonb, updated_at = CURRENT_TIMESTAMP
      WHERE id = $1 AND org_id = $2`,
    [prospectId, orgId, JSON.stringify(drafts)]
  );
  await logProspectActivity(orgId, prospectId, actor.userId, 'agent_drafts_saved',
    'LinkedIn drafts saved by Claude (connection note + follow-up)', { mcp_client: mcpClient, source_ids: ids });

  return {
    ok: true,
    prospect_id: prospectId,
    saved: DRAFT_INTENTS,
    connection_note: { chars: drafts.connection_request.chars, max: rules.connectionNoteMax },
    follow_up: { chars: drafts.post_accept_message.chars, max: rules.postAcceptMax },
    warnings: chk.warnings,
    next: 'Saved. Each draft goes into the approval queue when the campaign\'s sequence reaches that step — after the research is approved and the prospect is activated.',
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// addProspectsToCampaign
//
// Assigns only — enrollment stays with the rep (Activate in GoWarm), which is
// where research approval gates who goes out. Same mutate rule as the UI
// (owner or admin). The campaign's sequence must have server-side AI off, so
// nothing but Claude's drafts and the templates is ever used, and must have a
// LinkedIn connection step and a later LinkedIn step for the follow-up.
// Skips (with a reason) instead of failing the batch.
// ─────────────────────────────────────────────────────────────────────────────
async function addProspectsToCampaign({ actor, campaignId, prospectIds, subordinateIds = [] }) {
  const orgId = actor.orgId;
  const campaign = (await db.query(
    `SELECT id, name, status, owner_id, default_sequence_id
       FROM prospecting_campaigns WHERE id = $1 AND org_id = $2`,
    [campaignId, orgId]
  )).rows[0];
  if (!campaign) return fail(`Campaign ${campaignId} was not found.`);
  const access = await CampaignAccess.canMutateCampaign({ userId: actor.userId, orgId, subordinateIds }, campaign);
  if (!access.allowed) return fail(access.reason);
  if (['archived', 'completed'].includes(campaign.status)) {
    return fail(`Campaign "${campaign.name}" is ${campaign.status}; pick an active or paused campaign.`);
  }
  if (!campaign.default_sequence_id) {
    return fail(`Campaign "${campaign.name}" has no sequence yet. Set one first (set_campaign_sequence).`);
  }

  const seq = (await db.query(
    `SELECT id, name, ai_enabled FROM sequences WHERE id = $1 AND org_id = $2`,
    [campaign.default_sequence_id, orgId]
  )).rows[0];
  if (!seq) return fail(`The campaign's sequence (${campaign.default_sequence_id}) was not found.`);
  if (seq.ai_enabled !== false) {
    return fail(
      `Sequence "${seq.name}" has server-side AI personalisation on. Turn AI off for that sequence in GoWarm ` +
      '(or pick a campaign whose sequence has it off) so only your drafts and the templates are used.'
    );
  }
  const liSteps = (await db.query(
    `SELECT id, step_order, step_intent FROM sequence_steps
      WHERE sequence_id = $1 AND org_id = $2 AND channel = 'linkedin'
      ORDER BY step_order ASC`,
    [seq.id, orgId]
  )).rows;
  // Intent is explicit, or inferred at send time: the first LinkedIn step is
  // the connection request, a later one becomes the post-accept message once
  // they accept (PersonalizationDispatcher.inferIntent).
  const hasConnection = liSteps.some(s => s.step_intent === 'connection_request')
    || (liSteps.length > 0 && !liSteps[0].step_intent);
  const hasPostAccept = liSteps.some(s => s.step_intent === 'post_accept_message')
    || liSteps.slice(1).some(s => !s.step_intent);
  if (!hasConnection || !hasPostAccept) {
    return fail(
      `Sequence "${seq.name}" needs a LinkedIn connection-request step and a later LinkedIn step for the post-accept message ` +
      `(found ${liSteps.length} LinkedIn step${liSteps.length === 1 ? '' : 's'}).`
    );
  }

  const ids = [...new Set((Array.isArray(prospectIds) ? prospectIds : []).map(Number).filter(n => Number.isInteger(n) && n > 0))];
  if (!ids.length) return fail('Pass at least one prospect id.');
  if (ids.length > MAX_CAMPAIGN_BATCH) return fail(`At most ${MAX_CAMPAIGN_BATCH} prospects per call.`);

  const rows = (await db.query(
    `SELECT p.id, p.owner_id, p.campaign_id, p.stage, p.linkedin_status, p.agent_drafts,
            p.research_review_outcome,
            EXISTS (SELECT 1 FROM sequence_enrollments se
                     WHERE se.prospect_id = p.id AND se.org_id = p.org_id
                       AND se.status IN ('active','paused')) AS enrolled
       FROM prospects p
      WHERE p.org_id = $1 AND p.id = ANY($2::int[]) AND p.deleted_at IS NULL`,
    [orgId, ids]
  )).rows;
  const byId = new Map(rows.map(r => [r.id, r]));

  const skipped = [];
  const already = [];
  const eligible = [];
  for (const id of ids) {
    const r = byId.get(id);
    const d = r && r.agent_drafts && typeof r.agent_drafts === 'object' ? r.agent_drafts : {};
    if (!r)                                              skipped.push({ id, reason: 'not_found' });
    else if (r.owner_id !== actor.userId)                skipped.push({ id, reason: 'not_owner' });
    else if (r.campaign_id === campaign.id)              already.push(id);
    else if (r.campaign_id != null)                      skipped.push({ id, reason: 'in_other_campaign', campaign_id: r.campaign_id });
    else if (!PRE_OUTREACH_STAGES.includes(r.stage))     skipped.push({ id, reason: 'past_research_stage', stage: r.stage });
    else if (r.enrolled)                                 skipped.push({ id, reason: 'actively_enrolled' });
    else if (r.research_review_outcome === 'rejected')   skipped.push({ id, reason: 'research_rejected' });
    else if (r.linkedin_status !== 'verified')           skipped.push({ id, reason: 'linkedin_not_verified' });
    else if (!d.connection_request?.body || !d.post_accept_message?.body) skipped.push({ id, reason: 'no_drafts' });
    else eligible.push(id);
  }

  let added = [];
  if (eligible.length) {
    // campaign_id IS NULL re-checked so a concurrent assignment isn't overwritten.
    added = (await db.query(
      `UPDATE prospects SET campaign_id = $1, updated_at = CURRENT_TIMESTAMP
        WHERE org_id = $2 AND id = ANY($3::int[]) AND deleted_at IS NULL AND campaign_id IS NULL
        RETURNING id`,
      [campaign.id, orgId, eligible]
    )).rows.map(r => r.id);
    for (const id of eligible) if (!added.includes(id)) skipped.push({ id, reason: 'changed_meanwhile' });
    for (const id of added) {
      await logProspectActivity(orgId, id, actor.userId, 'campaign_assigned',
        `Added to campaign "${campaign.name}" by Claude`, { campaign_id: campaign.id });
    }
  }

  return {
    ok: true,
    campaign: { id: campaign.id, name: campaign.name, sequence: { id: seq.id, name: seq.name } },
    added,
    already_in_campaign: already,
    skipped,
    next: 'Not enrolled yet. In GoWarm the rep approves the account and prospect research, then activates the campaign; '
      + 'each LinkedIn draft then appears in the approval queue when its step comes due.',
  };
}

module.exports = {
  // reads
  findAccounts,
  getAccountContext,
  getDraftingRules,
  loadRules,
  loadAccountResearch,
  // writes
  saveAccountResearch,
  upsertProspect,
  saveProspectDrafts,
  addProspectsToCampaign,
  resolveAccountForWrite,
  // constants
  APPROACH_ROLES,
  LINKEDIN_STATUSES,
  SOURCE_TYPES,
  DRAFT_INTENTS,
  BRIEF_MAX_CHARS,
  EXCERPT_MAX_CHARS,
  VALUE_SHAPES,
  STORED_DOMAIN_SQL,
  PRE_OUTREACH_STAGES,
};
