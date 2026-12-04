// ─────────────────────────────────────────────────────────────────────────────
// services/agentResearch/agentChecks.js
//
// The checks GoWarm runs on everything Claude saves through the agent-research
// MCP tools (migration 2026_148). Pure functions — no database, no AI — so the
// same rules can be unit-tested and reused by the REST routes.
//
// Each check returns { ok, errors: string[], value } where `value` is the
// cleaned input to store. Errors are written for Claude to read and fix: they
// say which field, what's wrong and what is allowed. Nothing is silently
// truncated — an over-long brief or note is refused, not cut.
//
// The rules (agreed in the build plan):
//   • every signal cites a source saved in the same call
//   • sources are http(s) pages; excerpts ≤ 300 characters
//   • signal keys follow signal_defs.key's format; a catalogued key's value
//     must have the shape its predicate type can test
//   • connection note ≤ the org limit (default 200, max 300); post-accept ≤
//     the org post-accept cap; banned phrases, activity references and
//     required disclaimers via OutreachValidator; no {{merge tokens}}
//   • LinkedIn: 'verified' needs an /in/ profile URL; 'search' needs a
//     LinkedIn search URL and no profile URL
// ─────────────────────────────────────────────────────────────────────────────
'use strict';

const OutreachValidator = require('../OutreachValidator');
const { SIGNAL_KEY_RE } = require('../../config/prospectingConfigSchema');

const APPROACH_ROLES    = ['champion', 'economic_buyer', 'technical_evaluator', 'referral_path'];
const LINKEDIN_STATUSES = ['search', 'verified'];
const SOURCE_TYPES      = ['news', 'company_site', 'press_release', 'job_post', 'linkedin', 'filing', 'other'];
const CONFIDENCES       = ['high', 'medium', 'low'];

const LIMITS = {
  briefChars:          20000,  // = chk_account_research_brief
  prospectNotesChars:  8000,
  rationaleChars:      1000,
  sourcesPerRun:       50,
  sourcesPerProspect:  20,
  signalsPerRun:       25,
  sourceRefChars:      40,
  urlChars:            2000,   // = chk_research_sources_url
  titleChars:          500,
  publisherChars:      255,
  excerptChars:        300,    // = research_sources.excerpt varchar(300)
  labelChars:          255,
  signalValueJsonChars: 2000,
  setItems:            50,
  searchUrlChars:      1000,   // = prospects.linkedin_search_url
  nameChars:           100,
  titleFieldChars:     255,
  emailChars:          255,
};

const MERGE_TOKEN_RE = /\{\{[^}]*\}\}/;
const DATE_ONLY_RE   = /^\d{4}-\d{2}-\d{2}$/;
const EMAIL_RE       = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

// ── small helpers ────────────────────────────────────────────────────────────
const isObj = (v) => v != null && typeof v === 'object' && !Array.isArray(v);
const str = (v) => (typeof v === 'string' ? v.trim() : '');

function optStr(v, max, field, errors) {
  if (v == null || v === '') return null;
  if (typeof v !== 'string') { errors.push(`${field} must be text.`); return null; }
  const t = v.trim();
  if (!t) return null;
  if (t.length > max) { errors.push(`${field} is ${t.length} characters (max ${max}).`); return null; }
  return t;
}

function httpUrl(v, max, field, errors) {
  const t = str(v);
  if (!t) { errors.push(`${field} is required.`); return null; }
  if (t.length > max) { errors.push(`${field} is longer than ${max} characters.`); return null; }
  if (/\s/.test(t)) { errors.push(`${field} must not contain spaces.`); return null; }
  let u;
  try { u = new URL(t); } catch { errors.push(`${field} is not a valid URL: "${t}".`); return null; }
  if (u.protocol !== 'http:' && u.protocol !== 'https:') {
    errors.push(`${field} must start with http:// or https://.`); return null;
  }
  return t;
}

function dateOnly(v, field, errors) {
  if (v == null || v === '') return null;
  const t = str(v);
  if (!DATE_ONLY_RE.test(t) || Number.isNaN(new Date(`${t}T00:00:00Z`).getTime())) {
    errors.push(`${field} must be a date like 2026-11-14.`); return null;
  }
  return t;
}

// A timestamp no later than a day from now (clock skew allowance).
function pastTimestamp(v, field, errors) {
  if (v == null || v === '') return null;
  const d = new Date(v);
  if (Number.isNaN(d.getTime())) { errors.push(`${field} must be an ISO date or date-time.`); return null; }
  if (d.getTime() > Date.now() + 24 * 3600 * 1000) { errors.push(`${field} is in the future.`); return null; }
  return d.toISOString();
}

// ── Sources ──────────────────────────────────────────────────────────────────
/**
 * @param {Array} sources  [{ ref, url, title?, publisher?, published_at?, excerpt?, source_type?, retrieved_at? }]
 * @param {object} opts    { min, max, label }
 */
function checkSources(sources, { min = 1, max = LIMITS.sourcesPerRun, label = 'sources' } = {}) {
  const errors = [];
  if (sources == null) sources = [];
  if (!Array.isArray(sources)) return { ok: false, errors: [`${label} must be a list.`], value: [] };
  if (sources.length < min) errors.push(`At least ${min} source${min === 1 ? '' : 's'} required in ${label}.`);
  if (sources.length > max) errors.push(`At most ${max} ${label} per call (got ${sources.length}).`);

  const seenRefs = new Set();
  const seenUrls = new Set();
  const value = [];
  sources.slice(0, max).forEach((s, i) => {
    const f = `${label}[${i}]`;
    if (!isObj(s)) { errors.push(`${f} must be an object.`); return; }
    const ref = str(s.ref);
    if (!ref) errors.push(`${f}.ref is required (any short label, e.g. "s1"; signals cite it).`);
    else if (ref.length > LIMITS.sourceRefChars) errors.push(`${f}.ref is longer than ${LIMITS.sourceRefChars} characters.`);
    else if (seenRefs.has(ref)) errors.push(`${f}.ref "${ref}" is used twice.`);
    else seenRefs.add(ref);

    const url = httpUrl(s.url, LIMITS.urlChars, `${f}.url`, errors);
    if (url) {
      if (seenUrls.has(url)) errors.push(`${f}.url is listed twice: ${url}`);
      seenUrls.add(url);
    }
    const sourceType = s.source_type == null || s.source_type === '' ? 'other' : str(s.source_type);
    if (!SOURCE_TYPES.includes(sourceType)) {
      errors.push(`${f}.source_type must be one of: ${SOURCE_TYPES.join(', ')}.`);
    }
    value.push({
      ref,
      url,
      title:        optStr(s.title, LIMITS.titleChars, `${f}.title`, errors),
      publisher:    optStr(s.publisher, LIMITS.publisherChars, `${f}.publisher`, errors),
      published_at: dateOnly(s.published_at, `${f}.published_at`, errors),
      excerpt:      optStr(s.excerpt, LIMITS.excerptChars, `${f}.excerpt`, errors),
      source_type:  sourceType,
      retrieved_at: pastTimestamp(s.retrieved_at, `${f}.retrieved_at`, errors),
    });
  });
  return { ok: errors.length === 0, errors, value };
}

// ── Signal value shapes (what SignalPredicateEvaluator can test) ─────────────
function checkSignalValueShape(predicateType, value) {
  switch (predicateType) {
    case 'boolean':
      return typeof value === 'boolean' ? null : 'must be true or false';
    case 'number':
      return typeof value === 'number' && Number.isFinite(value) ? null : 'must be a number';
    case 'set':
    case 'geo': {
      const okStr = (x) => typeof x === 'string' && x.trim() !== '';
      if (okStr(value)) return null;
      if (Array.isArray(value) && value.length > 0 && value.length <= LIMITS.setItems && value.every(okStr)) return null;
      return `must be a string or a list of 1–${LIMITS.setItems} strings`;
    }
    case 'recency':
      return typeof value === 'string' && !Number.isNaN(new Date(value).getTime())
        ? null : 'must be an ISO date of the event, e.g. "2026-11-14"';
    default:
      return null;   // unknown type: nothing to check against
  }
}

/**
 * @param {Array} signals   [{ key, label?, value, observed_at?, confidence?, source_ref }]
 * @param {Set<string>} sourceRefs  refs saved in the same call
 * @param {Map<string, {predicateType:string,label:string}>} catalog  org signal_defs by key
 */
function checkSignals(signals, sourceRefs, catalog = new Map()) {
  const errors = [];
  if (signals == null) signals = [];
  if (!Array.isArray(signals)) return { ok: false, errors: ['signals must be a list.'], value: [] };
  if (signals.length > LIMITS.signalsPerRun) {
    errors.push(`At most ${LIMITS.signalsPerRun} signals per research run (got ${signals.length}).`);
  }
  const seenKeys = new Set();
  const value = [];
  signals.slice(0, LIMITS.signalsPerRun).forEach((s, i) => {
    const f = `signals[${i}]`;
    if (!isObj(s)) { errors.push(`${f} must be an object.`); return; }
    const key = str(s.key);
    if (!SIGNAL_KEY_RE.test(key)) {
      errors.push(`${f}.key "${key}" must be snake_case: a lowercase letter, then lowercase letters, digits or _ (max 100).`);
    } else if (seenKeys.has(key)) {
      errors.push(`${f}.key "${key}" appears twice; one value per key per research run.`);
    } else {
      seenKeys.add(key);
    }

    // The brief's rule: no signal without a source from this call.
    const ref = str(s.source_ref);
    if (!ref) errors.push(`${f}.source_ref is required — every signal must cite a source.`);
    else if (!sourceRefs.has(ref)) errors.push(`${f}.source_ref "${ref}" doesn't match any source ref in this call.`);

    if (s.value === undefined) errors.push(`${f}.value is required.`);
    else {
      let json;
      try { json = JSON.stringify(s.value); } catch { json = null; }
      if (json == null) errors.push(`${f}.value must be JSON (true/false, a number, text, or a list).`);
      else if (json.length > LIMITS.signalValueJsonChars) errors.push(`${f}.value is too large (max ${LIMITS.signalValueJsonChars} characters as JSON).`);
    }

    const def = catalog.get(key) || null;
    if (def && s.value !== undefined) {
      const shapeErr = checkSignalValueShape(def.predicateType, s.value);
      if (shapeErr) errors.push(`${f}.value for catalog signal "${key}" (${def.predicateType}) ${shapeErr}.`);
    }
    const label = optStr(s.label, LIMITS.labelChars, `${f}.label`, errors);
    if (!def && !label && key) {
      errors.push(`${f}.label is required for "${key}" because it isn't in the signal catalog (reps see the label).`);
    }

    const confidence = s.confidence == null || s.confidence === '' ? 'medium' : str(s.confidence);
    if (!CONFIDENCES.includes(confidence)) errors.push(`${f}.confidence must be high, medium or low.`);

    value.push({
      key,
      label: label || def?.label || null,
      value: s.value,
      observed_at: pastTimestamp(s.observed_at, `${f}.observed_at`, errors),
      confidence,
      source_ref: ref,
    });
  });
  return { ok: errors.length === 0, errors, value };
}

// ── Account research ─────────────────────────────────────────────────────────
function checkAccountResearch({ brief, sources, signals }, catalog) {
  const errors = [];
  const b = typeof brief === 'string' ? brief.trim() : '';
  if (!b) errors.push('brief is required.');
  else if (b.length > LIMITS.briefChars) errors.push(`brief is ${b.length} characters (max ${LIMITS.briefChars}).`);

  const src = checkSources(sources, { min: 1, max: LIMITS.sourcesPerRun, label: 'sources' });
  const refs = new Set(src.value.map(s => s.ref).filter(Boolean));
  const sig = checkSignals(signals, refs, catalog);
  const all = [...errors, ...src.errors, ...sig.errors];
  return { ok: all.length === 0, errors: all, value: { brief: b, sources: src.value, signals: sig.value } };
}

// ── LinkedIn ─────────────────────────────────────────────────────────────────
function linkedinHost(u) {
  const h = u.hostname.toLowerCase();
  return h === 'linkedin.com' || h.endsWith('.linkedin.com');
}

/** /in/<slug> profile URL → canonical https://www.linkedin.com/in/<slug>. */
function normalizeLinkedinProfileUrl(v) {
  const t = str(v);
  if (!t) return { url: null, slug: null };
  let u;
  try { u = new URL(/^https?:\/\//i.test(t) ? t : `https://${t}`); } catch { return { url: null, slug: null }; }
  if (!linkedinHost(u)) return { url: null, slug: null };
  const m = u.pathname.match(/^\/in\/([^/?#]+)/);
  if (!m) return { url: null, slug: null };
  return { url: `https://www.linkedin.com/in/${m[1]}`, slug: m[1].toLowerCase() };
}

function checkLinkedin({ linkedin_status, linkedin_url, linkedin_search_url }) {
  const errors = [];
  const status = str(linkedin_status);
  if (!LINKEDIN_STATUSES.includes(status)) {
    errors.push(`linkedin_status must be "verified" (you found their /in/ profile) or "search" (you couldn't confirm it).`);
    return { ok: false, errors, value: {} };
  }
  if (status === 'verified') {
    const { url, slug } = normalizeLinkedinProfileUrl(linkedin_url);
    if (!url) errors.push('linkedin_status "verified" needs linkedin_url as https://www.linkedin.com/in/<slug>.');
    if (linkedin_search_url) errors.push('Pass linkedin_search_url only with linkedin_status "search".');
    return { ok: errors.length === 0, errors, value: { linkedin_status: status, linkedin_url: url, slug, linkedin_search_url: null } };
  }
  // search
  if (linkedin_url) errors.push('linkedin_status "search" means the profile is not confirmed — leave linkedin_url empty and pass linkedin_search_url.');
  const su = httpUrl(linkedin_search_url, LIMITS.searchUrlChars, 'linkedin_search_url', errors);
  if (su) {
    try {
      if (!linkedinHost(new URL(su))) errors.push('linkedin_search_url must be a linkedin.com URL.');
    } catch { /* httpUrl already reported it */ }
  }
  return { ok: errors.length === 0, errors, value: { linkedin_status: status, linkedin_url: null, slug: null, linkedin_search_url: su } };
}

// ── Prospect ─────────────────────────────────────────────────────────────────
function checkProspect(input) {
  const errors = [];
  const firstName = optStr(input.first_name, LIMITS.nameChars, 'first_name', errors);
  const lastName  = optStr(input.last_name, LIMITS.nameChars, 'last_name', errors);
  const title     = optStr(input.title, LIMITS.titleFieldChars, 'title', errors);
  let email = optStr(input.email, LIMITS.emailChars, 'email', errors);
  if (email) {
    email = email.toLowerCase();
    if (!EMAIL_RE.test(email)) { errors.push(`email "${email}" is not a valid address.`); email = null; }
  }
  const approachRole = str(input.approach_role);
  if (!APPROACH_ROLES.includes(approachRole)) {
    errors.push(`approach_role must be one of: ${APPROACH_ROLES.join(', ')}.`);
  }
  const li = checkLinkedin(input);
  const notes = input.research_notes == null ? null
    : (typeof input.research_notes === 'string' ? input.research_notes.trim() : null);
  if (input.research_notes != null && typeof input.research_notes !== 'string') errors.push('research_notes must be text.');
  if (notes && notes.length > LIMITS.prospectNotesChars) {
    errors.push(`research_notes is ${notes.length} characters (max ${LIMITS.prospectNotesChars}).`);
  }
  const src = checkSources(input.sources, { min: 0, max: LIMITS.sourcesPerProspect, label: 'sources' });

  const all = [...errors, ...li.errors, ...src.errors];
  return {
    ok: all.length === 0,
    errors: all,
    value: {
      first_name: firstName, last_name: lastName, title, email,
      approach_role: approachRole,
      ...li.value,
      research_notes: notes || null,
      sources: src.value,
    },
  };
}

// ── Drafts ───────────────────────────────────────────────────────────────────
/**
 * @param {object} input  { connection_note, follow_up, rationale? }
 * @param {object} rules  { connectionMax, postAcceptMax, bannedExtra[], requiredDisclaimers[] }
 */
function checkDrafts(input, rules) {
  const errors = [];
  const warnings = [];
  const note = typeof input.connection_note === 'string' ? input.connection_note.trim() : '';
  const follow = typeof input.follow_up === 'string' ? input.follow_up.trim() : '';
  if (!note) errors.push('connection_note is required.');
  if (!follow) errors.push('follow_up (the message after they accept) is required.');
  const rationale = optStr(input.rationale, LIMITS.rationaleChars, 'rationale', errors);

  const caps = { linkedin: { connection_request: rules.connectionMax, post_accept: rules.postAcceptMax } };
  const run = (field, body, intent) => {
    if (!body) return;
    if (MERGE_TOKEN_RE.test(body)) errors.push(`${field} contains a {{merge token}}; write the final text for this person.`);
    const r = OutreachValidator.validateOutreach({ linkedin: { body } }, {
      channel: 'linkedin',
      intent,
      bannedExtra: rules.bannedExtra || [],
      requiredDisclaimers: rules.requiredDisclaimers || [],
      caps,
    });
    for (const b of r.blocking) errors.push(`${field}: ${b.replace(/^linkedin\.body /, '')}`);
    for (const w of r.warnings) warnings.push(`${field}: ${w}`);
  };
  run('connection_note', note, 'connection_request');
  run('follow_up', follow, 'post_accept_message');

  return {
    ok: errors.length === 0,
    errors,
    warnings,
    value: { connection_note: note, follow_up: follow, rationale },
  };
}

module.exports = {
  APPROACH_ROLES,
  LINKEDIN_STATUSES,
  SOURCE_TYPES,
  CONFIDENCES,
  LIMITS,
  checkSources,
  checkSignals,
  checkSignalValueShape,
  checkAccountResearch,
  checkLinkedin,
  normalizeLinkedinProfileUrl,
  checkProspect,
  checkDrafts,
};
