// SourceChips.js
//
// Shared pieces for research Claude saved through the GoWarm MCP tools
// (migration 2026_148): the web sources it rests on, and the why-now signals
// it found. Used by the account research panel, the Research Queue (prospect
// and account review) and the draft card.
//
//   <SourceChips sources={[{ id, url, title, publisher, sourceType }]} />
//   <SignalList signals={[...]} sources={[...]} />
//
// Sources come from the backend in either camelCase (review lists, draft
// provenance) or snake_case (account context); both are accepted.

import React from 'react';

// Only http(s) links are ever rendered as links — the server enforces this
// too, but a stored javascript: URL must never become clickable.
function safeHref(url) {
  return typeof url === 'string' && /^https?:\/\//i.test(url) ? url : null;
}

function hostOf(url) {
  try { return new URL(url).hostname.replace(/^www\./, ''); } catch { return null; }
}

const TYPE_ICON = {
  news: '📰', company_site: '🏢', press_release: '📣', job_post: '💼',
  linkedin: '🔗', filing: '📄', other: '🌐',
};

export default function SourceChips({ sources, label = 'Sources', max = 10 }) {
  const list = Array.isArray(sources) ? sources.filter(Boolean) : [];
  if (list.length === 0) return null;
  const shown = list.slice(0, max);
  return (
    <div style={{ display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: 6, marginTop: 6 }}>
      {label && <span style={{ fontSize: 11, color: '#6b7280', fontWeight: 600 }}>{label}:</span>}
      {shown.map((s, i) => {
        const href = safeHref(s.url);
        const type = s.sourceType || s.source_type || 'other';
        const text = s.publisher || hostOf(s.url) || s.title || 'source';
        const tip  = [s.title, s.publisher, s.url, s.excerpt].filter(Boolean).join('\n');
        const style = {
          display: 'inline-flex', alignItems: 'center', gap: 4,
          fontSize: 11, padding: '2px 8px', borderRadius: 999,
          background: '#F1F5F9', color: '#334155', border: '1px solid #E2E8F0',
          textDecoration: 'none', maxWidth: 220, overflow: 'hidden',
          whiteSpace: 'nowrap', textOverflow: 'ellipsis',
        };
        const inner = <><span aria-hidden="true">{TYPE_ICON[type] || TYPE_ICON.other}</span>{text}</>;
        return href ? (
          <a key={s.id || i} href={href} target="_blank" rel="noopener noreferrer" title={tip} style={style}>{inner}</a>
        ) : (
          <span key={s.id || i} title={tip} style={style}>{inner}</span>
        );
      })}
      {list.length > max && (
        <span style={{ fontSize: 11, color: '#6b7280' }}>+{list.length - max} more</span>
      )}
    </div>
  );
}

// ── Signals ──────────────────────────────────────────────────────────────────

export function formatSignalValue(v) {
  if (v === true) return 'Yes';
  if (v === false) return 'No';
  if (v == null) return '—';
  if (Array.isArray(v)) return v.join(', ');
  if (typeof v === 'object') return JSON.stringify(v);
  return String(v);
}

// What happened to a held signal (account_research_signals.publish_outcome /
// publish_reason). Reasons come from SignalService reconciliation.
export function signalOutcomeLabel(outcome, reason) {
  if (outcome === 'pending')   return { text: 'Published when approved', bg: '#FEF3C7', fg: '#92400E' };
  if (outcome === 'published') return { text: 'Published', bg: '#DCFCE7', fg: '#166534' };
  if (outcome === 'discarded') return { text: 'Not published', bg: '#F3F4F6', fg: '#6B7280' };
  if (outcome === 'skipped') {
    const why = {
      rep_override:     "kept the rep's value",
      stale_incoming:   'kept a newer value',
      lower_confidence: 'kept a higher-confidence value',
    }[reason] || reason || 'kept the existing value';
    return { text: `Not published — ${why}`, bg: '#F3F4F6', fg: '#6B7280' };
  }
  return null;
}

/**
 * signals: held signals ({ key, label, value, confidence, sourceId|source_id,
 *          publishOutcome|publish_outcome, publishReason|publish_reason }).
 * sources: the run's sources, to show the one each signal cites.
 */
export function SignalList({ signals, sources }) {
  const list = Array.isArray(signals) ? signals : [];
  if (list.length === 0) return null;
  const byId = new Map((Array.isArray(sources) ? sources : []).map(s => [s.id, s]));
  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginTop: 8 }}>
      {list.map((s, i) => {
        const src = byId.get(s.sourceId ?? s.source_id) || null;
        const outcome = signalOutcomeLabel(s.publishOutcome ?? s.publish_outcome, s.publishReason ?? s.publish_reason);
        return (
          <div key={s.id || s.key || i} style={{
            display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: 8,
            fontSize: 12, color: '#1f2937', padding: '6px 8px',
            background: '#fff', border: '1px solid #E5E7EB', borderRadius: 6,
          }}>
            <span style={{ fontWeight: 600 }}>⚡ {s.label || s.key}</span>
            <span style={{ color: '#374151' }}>{formatSignalValue(s.value)}</span>
            {s.confidence && <span style={{ fontSize: 11, color: '#6b7280' }}>{s.confidence} confidence</span>}
            {outcome && (
              <span style={{ fontSize: 10, fontWeight: 600, padding: '1px 6px', borderRadius: 4, background: outcome.bg, color: outcome.fg }}>
                {outcome.text}
              </span>
            )}
            {src && <SourceChips sources={[src]} label={null} />}
          </div>
        );
      })}
    </div>
  );
}
