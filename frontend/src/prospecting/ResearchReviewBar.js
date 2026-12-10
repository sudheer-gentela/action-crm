// prospecting/ResearchReviewBar.js
//
// Step 1.1b — research status and sign-off for one prospect, shown in the
// prospect panel's Intel tab.
//
//   Not flagged / failed / reviewed → "Flag for background research"
//   Queued or failed                → "Remove flag"
//   Ready for review                → "Approve research" (target → research)
//                                     and "Reject research" (reason required)
//
// Research never moves the stage by itself any more — including the manual
// "Generate Research Notes" button — so this bar is where a person signs off
// from the panel. Approve here sends no hook note; to add one, use the
// Research Queue, which has the full note / category / override form.
//
// Rejecting judges the research, not the prospect: stage unchanged, stored in
// research_review_* (never Disqualify / Nurture), and the prospect can be
// flagged again.
//
// 2026_148 — company research Claude saved through the GoWarm MCP tools.
// A prospect can't be approved on its own while their company's research is
// waiting and none is approved yet (server answers 409
// ACCOUNT_RESEARCH_PENDING). So while this prospect is waiting for review
// the bar looks up the company research and, when it blocks, shows a short
// summary with "Approve both" and a link to the account to read it in full
// — the same choice the Research Queue card offers.

import React, { useState, useEffect, useCallback } from 'react';
import { apiFetch } from './prospectingShared';
import { openAccount } from './openAccount';

const PRE_OUTREACH = ['target', 'research'];

const STATUS = {
  queued:           { label: 'Queued for research',  bg: '#EEF2FF', fg: '#3730A3' },
  researching:      { label: 'Researching now…',     bg: '#EEF2FF', fg: '#3730A3' },
  ready_for_review: { label: 'Ready for review',     bg: '#FEF3C7', fg: '#92400E' },
  failed:           { label: 'Research failed',      bg: '#FCEBEB', fg: '#A32D2D' },
};

function fmtWhen(ts) {
  if (!ts) return '';
  const d = new Date(String(ts).endsWith('Z') || String(ts).includes('+') ? ts : `${ts}Z`);
  return Number.isNaN(d.getTime()) ? '' : d.toLocaleString();
}

export default function ResearchReviewBar({ prospect, onChanged }) {
  const [busy,      setBusy]      = useState(false);
  const [error,     setError]     = useState('');
  const [rejecting, setRejecting] = useState(false);
  const [reason,    setReason]    = useState('');
  // research block of GET /accounts/:id/research ({ approved, pending, history })
  const [company,   setCompany]   = useState(null);
  // Server's note after approving, e.g. "company research was rejected".
  const [notice,    setNotice]    = useState('');

  const accountId   = prospect?.account?.id || prospect?.account_id || null;
  const accountName = prospect?.account?.name || prospect?.company_name || 'their company';
  const awaiting    = prospect?.research_status === 'ready_for_review';

  // Only looked up while this prospect waits for review — every other
  // prospect opens the panel without an extra call.
  const loadCompany = useCallback(async () => {
    if (!awaiting || !accountId) { setCompany(null); return; }
    try {
      const r = await apiFetch(`/accounts/${accountId}/research`);
      setCompany(r?.research || null);
    } catch {
      // No Prospecting access or no account: behave exactly as before.
      setCompany(null);
    }
  }, [awaiting, accountId]);

  useEffect(() => { loadCompany(); }, [loadCompany]);

  if (!prospect) return null;
  const status   = prospect.research_status || null;
  const outcome  = prospect.research_review_outcome || null;
  const preOut   = PRE_OUTREACH.includes(prospect.stage);
  const fit      = prospect.research_fit || null;

  const run = async (fn) => {
    setBusy(true);
    setError('');
    try {
      await fn();
      setRejecting(false);
      setReason('');
      if (onChanged) await onChanged();
    } catch (err) {
      setError(err.message || 'Something went wrong');
    } finally {
      setBusy(false);
    }
  };

  const flag    = () => run(() => apiFetch(`/prospects/${prospect.id}/flag-research`, { method: 'POST', body: '{}' }));
  const unflag  = () => run(() => apiFetch(`/prospects/${prospect.id}/flag-research`, { method: 'DELETE' }));
  // Mirrors the server gate: a waiting run blocks only while no approved
  // run is in force.
  const companyPending  = company?.pending || null;
  const needsCompany    = !!(companyPending && !company?.approved);
  const newerWaiting    = !!(companyPending && company?.approved);
  const companyRejected = !!(company && !company.approved && !company.pending && (company.history?.rejected || 0) > 0);

  const approve = () => run(async () => {
    try {
      const out = await apiFetch(`/prospects/${prospect.id}/approve-research`, {
        method: 'POST',
        body: JSON.stringify({
          signalSummary: null, signalCategory: null, signalSourceUrl: null, signalOverride: false,
          // The bar shows the company research when it blocks, so approving
          // here is the reviewer's "approve both".
          alsoApproveAccount: needsCompany,
        }),
      });
      setNotice(out?.warning || '');
    } catch (err) {
      if (err.code === 'ACCOUNT_RESEARCH_PENDING') {
        // Company research arrived after the panel loaded: show it.
        await loadCompany();
        throw new Error(`${accountName}'s research from Claude is waiting — review it below, then approve both.`);
      }
      throw err;
    }
  });
  const reject  = () => run(() => apiFetch(`/prospects/${prospect.id}/reject-research`, {
    method: 'POST',
    body: JSON.stringify({ reason: reason.trim() }),
  }));

  const chip = STATUS[status];
  const canFlag   = preOut && (!status || status === 'failed' || status === 'reviewed');
  const canUnflag = status === 'queued' || status === 'failed';
  const canReview = status === 'ready_for_review';

  // Nothing useful to show for a prospect past Research that was never in the pipeline.
  if (!preOut && !status && !outcome) return null;

  return (
    <div style={{
      border: '1px solid #e5e7eb', borderRadius: 8, padding: '10px 12px', marginBottom: 12,
      background: canReview ? '#FFFBEB' : '#fff',
    }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
        <span style={{ fontSize: 12, fontWeight: 700, color: '#374151' }}>Research</span>
        {chip ? (
          <span style={{ fontSize: 11, fontWeight: 600, padding: '2px 8px', borderRadius: 4, background: chip.bg, color: chip.fg }}>
            {chip.label}
          </span>
        ) : outcome ? (
          <span style={{
            fontSize: 11, fontWeight: 600, padding: '2px 8px', borderRadius: 4,
            background: outcome === 'approved' ? '#E1F5EE' : '#FAEEDA',
            color:      outcome === 'approved' ? '#0F6E56' : '#854F0B',
          }}>
            {outcome === 'approved' ? 'Approved' : 'Research rejected'}
          </span>
        ) : (
          <span style={{ fontSize: 11, color: '#6b7280' }}>Not flagged</span>
        )}
        {status === 'queued' && prospect.research_next_attempt_at && (
          <span style={{ fontSize: 11, color: '#6b7280' }}>runs after {fmtWhen(prospect.research_next_attempt_at)}</span>
        )}
        {outcome && prospect.research_reviewed_at && !chip && (
          <span style={{ fontSize: 11, color: '#6b7280' }}>{fmtWhen(prospect.research_reviewed_at)}</span>
        )}

        <div style={{ flex: 1 }} />

        {canReview && (
          <>
            <button onClick={approve} disabled={busy} style={btn('#10b981', '#fff', 'none')}
                    title={needsCompany
                      ? `Approve this prospect and ${accountName}'s research`
                      : prospect.stage === 'target' ? 'Approve and move to Research' : 'Approve this research'}>
              {needsCompany ? '✓ Approve both' : '✓ Approve research'}
            </button>
            <button onClick={() => setRejecting(r => !r)} disabled={busy} style={btn('#fff', '#92400E', '1px solid #FCD34D')}
                    title="The research isn't good enough. The prospect stays where they are and can be flagged again.">
              ↺ Reject research
            </button>
          </>
        )}
        {canFlag && (
          <button onClick={flag} disabled={busy} style={btn('#fff', '#0F766E', '1px solid #0F9D8E')}
                  title="Queue background AI research. You'll approve or reject the result.">
            🔎 {status === 'failed' ? 'Try research again' : 'Flag for background research'}
          </button>
        )}
        {canUnflag && (
          <button onClick={unflag} disabled={busy} style={btn('#fff', '#374151', '1px solid #d1d5db')}>
            Remove flag
          </button>
        )}
      </div>

      {canReview && needsCompany && (
        <div style={{ marginTop: 10, padding: '10px 12px', background: '#fff', border: '1px solid #FCD34D', borderRadius: 6 }}>
          <div style={{ fontSize: 12, fontWeight: 700, color: '#92400E' }}>
            🏢 {accountName}'s research from Claude is waiting for review
          </div>
          {companyPending.brief && (
            <div style={{ fontSize: 12, color: '#374151', whiteSpace: 'pre-wrap', marginTop: 6, maxHeight: 120, overflowY: 'auto', lineHeight: 1.45 }}>
              {companyPending.brief.length > 600 ? companyPending.brief.slice(0, 600) + '…' : companyPending.brief}
            </div>
          )}
          <div style={{ fontSize: 11, color: '#6b7280', marginTop: 6 }}>
            {(companyPending.signals || []).length} signal{(companyPending.signals || []).length === 1 ? '' : 's'}
            {' · '}{(companyPending.sources || []).length} source{(companyPending.sources || []).length === 1 ? '' : 's'}
            {' · '}"Approve both" above approves this prospect and the company research, and publishes its signals.
          </div>
          <div style={{ display: 'flex', gap: 8, marginTop: 8, flexWrap: 'wrap' }}>
            <button onClick={() => openAccount(accountId)} style={btn('#fff', '#1A3A5C', '1px solid #d1d5db')}
                    title="Read the full company research, its signals and sources, on the account">
              Open account →
            </button>
          </div>
        </div>
      )}
      {canReview && newerWaiting && (
        <div style={{ fontSize: 11, color: '#6b7280', marginTop: 6 }}>
          Newer research on {accountName} from Claude is waiting —{' '}
          <button onClick={() => openAccount(accountId)} style={linkBtn}>review it on the account</button>.
        </div>
      )}
      {canReview && companyRejected && (
        <div style={{ fontSize: 12, color: '#991b1b', marginTop: 6 }}>
          ⚠ Claude's research on {accountName} was rejected. You can still approve this prospect.
        </div>
      )}

      {status === 'failed' && prospect.research_last_error && (
        <div style={{ fontSize: 12, color: '#991b1b', marginTop: 6 }}>Last error: {prospect.research_last_error}</div>
      )}
      {status === 'queued' && prospect.research_last_error && (
        <div style={{ fontSize: 12, color: '#6b7280', marginTop: 6 }}>Paused: {prospect.research_last_error}</div>
      )}
      {outcome === 'rejected' && !chip && prospect.research_review_reason && (
        <div style={{ fontSize: 12, color: '#6b7280', marginTop: 6 }}>Reason: {prospect.research_review_reason}</div>
      )}
      {!status && fit && fit.verdict === 'disqualified' && (
        <div style={{ fontSize: 12, color: '#6b7280', marginTop: 6 }}>
          Not flagged when added — fit check: {(fit.reasons || []).join('; ') || 'did not pass'}.
          You can still flag them.
        </div>
      )}
      {canReview && (
        <div style={{ fontSize: 11, color: '#92400E', marginTop: 6 }}>
          Approving here adds no hook note. To add one, use Prospecting → Research → Ready for review.
        </div>
      )}

      {rejecting && (
        <div style={{ marginTop: 10 }}>
          <textarea
            value={reason}
            onChange={e => setReason(e.target.value)}
            rows={2}
            maxLength={1000}
            placeholder="What was wrong with the research? (required)"
            style={{ width: '100%', fontSize: 13, padding: '6px 8px', border: '1px solid #d1d5db', borderRadius: 5, fontFamily: 'inherit', resize: 'vertical', boxSizing: 'border-box' }}
          />
          <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8, marginTop: 6 }}>
            <button onClick={() => { setRejecting(false); setReason(''); }} disabled={busy} style={btn('#fff', '#374151', '1px solid #d1d5db')}>
              Cancel
            </button>
            <button onClick={reject} disabled={busy || !reason.trim()}
                    style={btn(reason.trim() ? '#B45309' : '#d1d5db', '#fff', 'none')}>
              {busy ? 'Rejecting…' : 'Reject research'}
            </button>
          </div>
        </div>
      )}

      {notice && <div style={{ fontSize: 12, color: '#92400E', marginTop: 6 }}>Approved. {notice}</div>}
      {error && <div style={{ fontSize: 12, color: '#dc2626', marginTop: 6 }}>⚠️ {error}</div>}
    </div>
  );
}

const linkBtn = {
  background: 'none', border: 'none', padding: 0, color: '#4F46E5',
  cursor: 'pointer', fontSize: 11, textDecoration: 'underline',
};

function btn(bg, fg, border) {
  return {
    padding: '5px 12px', fontSize: 12, fontWeight: 600, borderRadius: 6,
    background: bg, color: fg, border, cursor: 'pointer',
  };
}
