// AccountResearchPanel.js
//
// Account detail section for research Claude saved through the GoWarm MCP
// tools (migration 2026_148). Shows the research waiting for review (with
// Approve / Reject), the approved research in force, what happened to each
// signal, the sources, and the prospects Claude researched at this company.
//
// Data: GET /accounts/:id/research — the same picture Claude gets from
// get_account_context, so keys are snake_case.
//
// Hidden when the account has no Claude research at all, or when the user
// lacks the Prospecting module (the route answers 403), the same way the
// Prospecting section next to it hides.

import React, { useState, useEffect, useCallback } from 'react';
import { apiService } from './apiService';
import SourceChips, { SignalList } from './SourceChips';

const ROLE_LABEL = {
  champion: 'Champion',
  economic_buyer: 'Economic buyer',
  technical_evaluator: 'Technical evaluator',
  referral_path: 'Referral path',
};

const REVIEW_LABEL = {
  approved: { text: 'Research approved', bg: '#DCFCE7', fg: '#166534' },
  rejected: { text: 'Research rejected', bg: '#FEE2E2', fg: '#991B1B' },
};

function fmtDate(d) {
  if (!d) return '';
  const dt = new Date(d);
  return Number.isNaN(dt.getTime()) ? '' : dt.toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
}

function errMessage(err, fallback) {
  return err?.response?.data?.error?.message || err?.message || fallback;
}

function Badge({ text, bg, fg }) {
  return (
    <span style={{ fontSize: 10, fontWeight: 700, padding: '1px 6px', borderRadius: 4, background: bg, color: fg, whiteSpace: 'nowrap' }}>
      {text}
    </span>
  );
}

// A research brief is Claude's prose; keep its paragraphs, cap the height so
// a long brief doesn't push the rest of the account off screen.
function Brief({ text }) {
  if (!text) return null;
  return (
    <div style={{
      fontSize: 13, color: '#1f2937', lineHeight: 1.5, whiteSpace: 'pre-wrap',
      maxHeight: 260, overflowY: 'auto', marginTop: 6,
    }}>{text}</div>
  );
}

export default function AccountResearchPanel({ accountId }) {
  const [data, setData]       = useState(null);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy]       = useState(false);
  const [rejecting, setRejecting] = useState(false);
  const [reason, setReason]   = useState('');
  const [flash, setFlash]     = useState(null);

  const load = useCallback(() => {
    if (!accountId) return Promise.resolve();
    return apiService.accountProspecting.getResearch(accountId)
      .then(res => setData(res.data || null))
      // 403 (no Prospecting module) or 404 → nothing to show.
      .catch(() => setData(null));
  }, [accountId]);

  useEffect(() => {
    setLoading(true);
    setRejecting(false);
    setReason('');
    setFlash(null);
    load().finally(() => setLoading(false));
  }, [load]);

  if (loading || !data || !data.research) return null;

  const { approved, pending, history } = data.research;
  const claudeProspects = (data.prospects || []).filter(p =>
    p.created_via === 'agent' || p.has_agent_drafts || p.approach_role || p.linkedin_status
  );
  const hasHistory = (history?.rejected || 0) + (history?.superseded || 0) > 0;
  if (!approved && !pending && !hasHistory && claudeProspects.length === 0) return null;

  const approve = async () => {
    setBusy(true); setFlash(null);
    try {
      const res = await apiService.accountProspecting.approveResearch(pending.id);
      const n = res.data?.signalsPublished || 0;
      // signalsNotPublished: [{ key, reason }] — an existing value was kept.
      const kept = (res.data?.signalsNotPublished || []).length;
      setFlash({ type: 'success', msg: `Approved. ${n} signal${n === 1 ? '' : 's'} published${kept ? `, ${kept} not published` : ''}; the brief is now the account's research notes.` });
      await load();
    } catch (err) {
      setFlash({ type: 'error', msg: errMessage(err, 'Could not approve the research') });
      await load();
    } finally {
      setBusy(false);
    }
  };

  const reject = async () => {
    if (!reason.trim()) return;
    setBusy(true); setFlash(null);
    try {
      await apiService.accountProspecting.rejectResearch(pending.id, reason.trim());
      setFlash({ type: 'success', msg: 'Rejected. Its signals were not published.' });
      setRejecting(false); setReason('');
      await load();
    } catch (err) {
      setFlash({ type: 'error', msg: errMessage(err, 'Could not reject the research') });
      await load();
    } finally {
      setBusy(false);
    }
  };

  const pendingSignals = pending?.signals || [];
  const waitingProspects = claudeProspects.filter(p => p.research_status === 'ready_for_review').length;

  return (
    <div className="detail-section">
      <h3>🔎 Research from Claude</h3>

      {flash && (
        <div style={{
          padding: '8px 12px', borderRadius: 6, fontSize: 12, marginBottom: 10,
          background: flash.type === 'error' ? '#fef2f2' : '#ecfdf5',
          color:      flash.type === 'error' ? '#991b1b' : '#065f46',
          border: '1px solid ' + (flash.type === 'error' ? '#fecaca' : '#a7f3d0'),
        }}>{flash.msg}</div>
      )}

      {/* Waiting for review */}
      {pending && (
        <div style={{ border: '1px solid #FCD34D', background: '#FFFBEB', borderRadius: 8, padding: 12, marginBottom: 12 }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
            <Badge text="Waiting for review" bg="#FEF3C7" fg="#92400E" />
            <span style={{ fontSize: 11, color: '#6b7280' }}>
              Saved {fmtDate(pending.created_at)}{pending.created_by ? ` · Claude acting as ${pending.created_by}` : ''}
            </span>
          </div>
          {approved && (
            <div style={{ fontSize: 11, color: '#92400E', marginTop: 6 }}>
              Approving replaces the research approved on {fmtDate(approved.reviewed_at || approved.created_at)}.
            </div>
          )}
          <Brief text={pending.brief} />
          <SignalList signals={pendingSignals} sources={pending.sources} />
          <SourceChips sources={pending.sources} />
          <div style={{ fontSize: 11, color: '#6b7280', marginTop: 8 }}>
            Approving publishes {pendingSignals.length ? `the ${pendingSignals.length} signal${pendingSignals.length === 1 ? '' : 's'} above` : 'any signals'} to this account
            and copies the brief into its research notes.
            {waitingProspects > 0 && ` ${waitingProspects} prospect${waitingProspects === 1 ? ' is' : 's are'} also waiting for review in the Research Queue.`}
          </div>

          {!rejecting ? (
            <div style={{ display: 'flex', gap: 8, marginTop: 10 }}>
              <button onClick={approve} disabled={busy} style={btn('#16a34a', busy)}>
                {busy ? 'Working…' : '✓ Approve research'}
              </button>
              <button onClick={() => setRejecting(true)} disabled={busy} style={btnOutline(busy)}>
                Reject…
              </button>
            </div>
          ) : (
            <div style={{ marginTop: 10 }}>
              <textarea
                value={reason}
                onChange={e => setReason(e.target.value)}
                placeholder="What was wrong with the research? (required)"
                rows={2}
                style={{ width: '100%', boxSizing: 'border-box', fontSize: 13, padding: '6px 10px', border: '1px solid #d1d5db', borderRadius: 6, fontFamily: 'inherit' }}
              />
              <div style={{ display: 'flex', gap: 8, marginTop: 6 }}>
                <button onClick={reject} disabled={busy || !reason.trim()} style={btn('#dc2626', busy || !reason.trim())}>
                  {busy ? 'Working…' : 'Reject research'}
                </button>
                <button onClick={() => { setRejecting(false); setReason(''); }} disabled={busy} style={btnOutline(busy)}>
                  Cancel
                </button>
              </div>
            </div>
          )}
        </div>
      )}

      {/* In force */}
      {approved && (
        <div style={{ border: '1px solid #E5E7EB', borderRadius: 8, padding: 12, marginBottom: 12 }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
            <Badge text="Approved" bg="#DCFCE7" fg="#166534" />
            <span style={{ fontSize: 11, color: '#6b7280' }}>
              Saved {fmtDate(approved.created_at)}
              {approved.reviewed_by ? ` · approved by ${approved.reviewed_by}` : ''}
              {approved.reviewed_at ? ` on ${fmtDate(approved.reviewed_at)}` : ''}
            </span>
          </div>
          <Brief text={approved.brief} />
          <SignalList signals={approved.signals} sources={approved.sources} />
          <SourceChips sources={approved.sources} />
        </div>
      )}

      {hasHistory && (
        <div style={{ fontSize: 11, color: '#9ca3af', marginBottom: 10 }}>
          Earlier runs: {history.rejected || 0} rejected, {history.superseded || 0} replaced.
        </div>
      )}

      {/* Prospects Claude researched here (any owner) */}
      {claudeProspects.length > 0 && (
        <div>
          <div style={{ fontSize: 12, fontWeight: 600, color: '#374151', marginBottom: 6 }}>
            Prospects Claude researched ({claudeProspects.length})
          </div>
          <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
            {claudeProspects.map(p => <ProspectRow key={p.id} p={p} />)}
          </div>
        </div>
      )}
    </div>
  );
}

function ProspectRow({ p }) {
  const review = REVIEW_LABEL[p.research_review_outcome] ||
    (p.research_status === 'ready_for_review' ? { text: 'Waiting for review', bg: '#FEF3C7', fg: '#92400E' } : null);
  return (
    <div
      onClick={() => window.dispatchEvent(new CustomEvent('navigate', { detail: { tab: 'prospecting' } }))}
      style={{
        display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap', cursor: 'pointer',
        padding: '6px 8px', border: '1px solid #F1F5F9', borderRadius: 6, fontSize: 12,
      }}
    >
      <span style={{ fontWeight: 600, color: '#111827' }}>{p.name || '(no name)'}</span>
      {p.title && <span style={{ color: '#6b7280' }}>{p.title}</span>}
      {p.created_via === 'agent' && <Badge text="Added by Claude" bg="#EEF2FF" fg="#4338CA" />}
      {p.approach_role && <Badge text={ROLE_LABEL[p.approach_role] || p.approach_role} bg="#F5F3FF" fg="#6D28D9" />}
      {review && <Badge {...review} />}
      {p.has_agent_drafts && <Badge text="Drafts saved" bg="#F1F5F9" fg="#334155" />}
      <LinkedinLink p={p} />
      {p.owner?.name && <span style={{ marginLeft: 'auto', color: '#9ca3af', fontSize: 11 }}>{p.owner.name}</span>}
    </div>
  );
}

// 'verified' = an /in/ profile is known; 'search' = Claude couldn't confirm
// one and left a LinkedIn search for the rep to run (such prospects aren't
// added to campaigns until the profile is set).
// A profile URL wins over the status: since 2026_149 setting the URL flips
// 'search' to 'verified' in the DB, but a row loaded before that (or a
// screen that hasn't refetched) must not keep telling the rep to search.
const PROFILE_RE = /^https?:\/\/([a-z0-9-]+\.)*linkedin\.com\/in\/[^/?#\s]+/i;
export function LinkedinLink({ p }) {
  const status = p.linkedin_status ?? p.linkedinStatus;
  const profile = p.linkedin_url ?? p.linkedinUrl;
  const search = p.linkedin_search_url ?? p.linkedinSearchUrl;
  const stop = (e) => e.stopPropagation();
  const ok = (u) => typeof u === 'string' && /^https?:\/\//i.test(u);
  if ((status === 'verified' || status === 'search') && typeof profile === 'string' && PROFILE_RE.test(profile)) {
    return <a href={profile} target="_blank" rel="noopener noreferrer" onClick={stop} style={{ fontSize: 11, color: '#0a66c2' }}>LinkedIn ✓</a>;
  }
  if (status === 'search') {
    return ok(search)
      ? <a href={search} target="_blank" rel="noopener noreferrer" onClick={stop} style={{ fontSize: 11, color: '#b45309' }}>Find on LinkedIn</a>
      : <span style={{ fontSize: 11, color: '#b45309' }}>LinkedIn not found</span>;
  }
  return null;
}

function btn(color, disabled) {
  return {
    padding: '6px 12px', fontSize: 12, fontWeight: 600, borderRadius: 6, border: 'none',
    background: color, color: '#fff', cursor: disabled ? 'not-allowed' : 'pointer', opacity: disabled ? 0.6 : 1,
  };
}

function btnOutline(disabled) {
  return {
    padding: '6px 12px', fontSize: 12, fontWeight: 600, borderRadius: 6,
    border: '1px solid #d1d5db', background: '#fff', color: '#374151',
    cursor: disabled ? 'not-allowed' : 'pointer', opacity: disabled ? 0.6 : 1,
  };
}
