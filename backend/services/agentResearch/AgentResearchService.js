// ─────────────────────────────────────────────────────────────────────────────
// services/agentResearch/AgentResearchService.js
//
// Claude as the research interface, GoWarm as the store (migration 2026_148).
// Claude does the web research and drafting on the rep's own plan; this
// service only READS what GoWarm already knows and (Phase 3) STORES and CHECKS
// what Claude sends. It never calls an AI model.
//
// Shared by the MCP tools (mcp-server.mjs) and the REST routes the GoWarm
// screens use, so both see the same account match and the same rules.
//
// PHASE 2 (this file so far) — reads:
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
const SkillContextService = require('../SkillContextService');
const OutreachValidator = require('../OutreachValidator');
const SignalRegistryService = require('../SignalRegistryService');
const SignalService = require('../SignalService');
const CampaignAccess = require('../CampaignAccess');

// ── Constants shared with the write tools (Phase 3/4) ────────────────────────
const APPROACH_ROLES   = ['champion', 'economic_buyer', 'technical_evaluator', 'referral_path'];
const LINKEDIN_STATUSES = ['search', 'verified'];
const SOURCE_TYPES     = ['news', 'company_site', 'press_release', 'job_post', 'linkedin', 'filing', 'other'];
const DRAFT_INTENTS    = ['connection_request', 'post_accept_message'];
const BRIEF_MAX_CHARS  = 20000;   // = chk_account_research_brief
const EXCERPT_MAX_CHARS = 300;    // = research_sources.excerpt varchar(300)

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
      sources: sources.filter(s => s.account_research_id === run.id).map(({ account_research_id, ...s }) => s),
      signals: signals.filter(s => s.account_research_id === run.id).map(({ account_research_id, ...s }) => s),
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
    return {
      ok: true,
      found: false,
      matched_by: null,
      domain: match.domain,
      note: accountId
        ? `Account ${accountId} was not found in your org.`
        : 'No account in GoWarm matches this company. It is new to GoWarm; upsert_account_research will create the account.',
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
// getDraftingRules
//
// Org rules with the campaign override and the rep's own layer applied by
// SkillContextService.buildOrgContext — the same cascade the server-side
// outreach skill uses, so Claude and the skill write to one set of rules.
// clientRun mirrors buildProspectSkillContext: a campaign whose pinned sender
// belongs to a client suppresses the rep's own additions.
// ─────────────────────────────────────────────────────────────────────────────
async function getDraftingRules({ actor, campaignId = null, subordinateIds = [] }) {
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
    const access = await CampaignAccess.canAccessCampaign(
      { userId: actor.userId, orgId, subordinateIds }, campaign
    );
    if (!access.allowed) return { ok: false, message: access.reason };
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

module.exports = {
  findAccounts,
  getAccountContext,
  getDraftingRules,
  // Shared with the write tools / checks (Phase 3-4).
  loadAccountResearch,
  APPROACH_ROLES,
  LINKEDIN_STATUSES,
  SOURCE_TYPES,
  DRAFT_INTENTS,
  BRIEF_MAX_CHARS,
  EXCERPT_MAX_CHARS,
  VALUE_SHAPES,
  STORED_DOMAIN_SQL,
};
