// prospecting/ResearchQueueView.js
//
// Slice 2 — Researcher workflow. A focused, one-prospect-at-a-time editor for
// the researcher to optionally write a hook note that feeds personalisation.
//
// Flow:
//   1. Pick a campaign (campaign picker at top)
//   2. Queue loads `target`-stage prospects in that campaign
//   3. Current prospect shows: LinkedIn URL (click-out), LinkedIn-capture
//      status badge, account research (read-only), researcher note textarea
//      (OPTIONAL), signal category dropdown, optional source URL, and an
//      "Use this as the hook" override checkbox.
//   4. Approve → POST /:id/approve-research → next prospect
//      - With no note: prospect advances; the skill auto-picks a hook from
//        LinkedIn activity + account enrichment.
//      - With a note (hint mode): the note flows to the skill as additional
//        context; the skill chooses whether to use it.
//      - With a note + override checked: the skill MUST anchor on the note.
//   5. Skip / Disqualify → mark as disqualified with a reason
//
// Step 1.1b adds a second view, "Ready for review": prospects whose
// background AI research has finished (flagged at intake, from the extension,
// by hand or by the agent). The card shows that research, and next to
// Approve there's "Reject research" (reason required). Rejecting judges the
// RESEARCH, not the prospect: the stage is unchanged and it is stored apart
// from Disqualify / Nurture. "All targets" is the original per-campaign view.
//   GET  /api/prospects/research-review?scope=mine|all&campaignId=
//   POST /api/prospects/:id/reject-research
//
// The capture badge is informational only — it doesn't block approval.
// Researchers use the GoWarmCRM Chrome extension on the prospect's LinkedIn
// page to populate the linkedin_profiles row that the badge reflects.
//
// 2026_148 — research Claude saved through the GoWarm MCP tools:
//   • The review card shows Claude's research, its sources, the approach role,
//     LinkedIn status and Claude's drafts (read-only — they send from the
//     sequence after approval).
//   • Order rule: a company's research is normally approved before its
//     prospects. When it is still waiting, the card shows it and offers
//     "Approve both" (alsoApproveAccount) or "Approve company only". When it
//     was rejected the prospect can still be approved, with a warning.
//   • Bulk approve / reject of the loaded prospects ("Also approve their
//     company research", on by default), and an "Accounts" tab for company
//     research with single and bulk approve / reject.
//   POST /api/prospects/research-review/bulk-approve  { prospectIds, alsoApproveAccounts }
//   POST /api/prospects/research-review/bulk-reject   { prospectIds, reason }
//   GET  /api/accounts/research-review?scope=mine|all
//   POST /api/accounts/research/:id/approve | /:id/reject { reason }
//   POST /api/accounts/research/bulk-approve { researchIds } | bulk-reject { researchIds, reason }
//
// Backend:
//   GET  /api/prospecting-campaigns/:id/research-queue
//   POST /api/prospects/:id/approve-research
//   PATCH /api/prospects/:id   (for disqualify)

import React, { useState, useEffect, useCallback } from 'react';
import { apiFetch } from './prospectingShared';
import SourceChips, { SignalList } from '../SourceChips';
import { LinkedinLink } from '../AccountResearchPanel';

const HOOK_CATEGORIES = [
  { value: 'prospect_post',       label: "Prospect's own post" },
  { value: 'prospect_comment',    label: "Prospect's comment on someone else's post" },
  { value: 'account_event',       label: 'Account event (funding, hiring, launch)' },
  { value: 'account_post',        label: 'Company post' },
  { value: 'tech_stack',          label: 'Tech stack overlap' },
  { value: 'role_curiosity',      label: 'Role + stage curiosity (no specific signal)' },
  // researcher_override is the category the backend defaults to when the
  // researcher writes a note. It's last in the list because most researchers
  // who categorise their note will pick one of the six above — picking
  // researcher_override is appropriate when the note doesn't fit any
  // category (e.g., context from a conversation, a referral, a podcast).
  { value: 'researcher_override', label: "Researcher's own note (doesn't fit other categories)" },
];

// How a prospect came to be researched (prospects.research_flag_source).
const FLAG_SOURCE_LABELS = {
  intake:    'at intake (fit check passed)',
  extension: 'from the extension',
  manual:    'by hand',
  agent:     'by the agent',
};

// prospects.approach_role — how Claude suggests approaching the person.
const ROLE_LABEL = {
  champion:            'Champion',
  economic_buyer:      'Economic buyer',
  technical_evaluator: 'Technical evaluator',
  referral_path:       'Referral path',
};

// Skip reasons from the bulk endpoints (error codes, lower-cased).
const SKIP_REASON = {
  not_awaiting_review:      'no longer waiting for review',
  not_found:                'not found',
  account_research_pending: "company research still waiting (box unticked)",
  wrong_stage:              'already past research',
};

function skipSummary(skipped) {
  const by = {};
  for (const s of skipped || []) by[s.reason] = (by[s.reason] || 0) + 1;
  return Object.entries(by).map(([r, n]) => `${n} ${SKIP_REASON[r] || r.replace(/_/g, ' ')}`).join(', ');
}

// Human-readable "X days ago" for the capture badge.
function formatRelative(iso) {
  if (!iso) return null;
  const t = Date.parse(iso);
  if (!Number.isFinite(t)) return null;
  const sec = Math.max(0, Math.floor((Date.now() - t) / 1000));
  if (sec < 60)        return 'just now';
  if (sec < 3600)      return `${Math.floor(sec / 60)}m ago`;
  if (sec < 86400)     return `${Math.floor(sec / 3600)}h ago`;
  if (sec < 86400 * 7) return `${Math.floor(sec / 86400)}d ago`;
  if (sec < 86400 * 30) return `${Math.floor(sec / (86400 * 7))}w ago`;
  return `${Math.floor(sec / (86400 * 30))}mo ago`;
}

export default function ResearchQueueView() {
  const [campaigns,   setCampaigns]   = useState([]);
  const [campaignId,  setCampaignId]  = useState(null);
  // 'review'   = prospect research waiting for sign-off (step 1.1b);
  // 'accounts' = company research Claude saved, waiting for sign-off (2026_148);
  // 'target'   = the original per-campaign list of target-stage prospects.
  const [mode,        setMode]        = useState('review');
  const [scope,       setScope]       = useState('mine');
  const [reviewCampaignId, setReviewCampaignId] = useState('');
  const [counts,      setCounts]      = useState(null);
  const [queue,       setQueue]       = useState([]);    // current page of prospects
  const [total,       setTotal]       = useState(0);
  const [idx,         setIdx]         = useState(0);     // index into queue
  const [loading,     setLoading]     = useState(true);
  const [error,       setError]       = useState('');
  const [flash,       setFlash]       = useState(null);
  // Company research (Accounts tab). accountCount feeds the tab label in
  // every mode, so it's loaded separately from the list.
  const [accountItems, setAccountItems] = useState([]);
  const [accountTotal, setAccountTotal] = useState(0);
  const [accountCount, setAccountCount] = useState(null);
  // Bulk actions: selected ids (prospect ids in 'review', research ids in
  // 'accounts') and the outcome of the last bulk call, kept until dismissed
  // because skips need reading.
  const [selected,    setSelected]    = useState(() => new Set());
  const [bulkResult,  setBulkResult]  = useState(null);

  // Load campaigns on mount.
  useEffect(() => {
    (async () => {
      try {
        const r = await apiFetch('/prospecting-campaigns?status=active');
        const list = r.campaigns || [];
        setCampaigns(list);
        if (list.length > 0) setCampaignId(list[0].id);
      } catch (err) {
        setError('Failed to load campaigns: ' + err.message);
      } finally {
        setLoading(false);
      }
    })();
  }, []);

  // Load queue when campaign changes.
  const loadQueue = useCallback(async (cid) => {
    if (!cid) return;
    setLoading(true);
    setError('');
    try {
      const r = await apiFetch(`/prospecting-campaigns/${cid}/research-queue?limit=50&offset=0&stage=target`);
      setQueue(r.prospects || []);
      setTotal(r.total || 0);
      setIdx(0);
    } catch (err) {
      setError('Failed to load research queue: ' + err.message);
      setQueue([]);
      setTotal(0);
    } finally {
      setLoading(false);
    }
  }, []);

  const loadReview = useCallback(async () => {
    setLoading(true);
    setError('');
    try {
      const q = new URLSearchParams({ scope, limit: '50', offset: '0' });
      if (reviewCampaignId) q.set('campaignId', String(reviewCampaignId));
      const r = await apiFetch(`/prospects/research-review?${q.toString()}`);
      setQueue(r.prospects || []);
      setTotal(r.total || 0);
      setCounts(r.counts || null);
      setIdx(0);
    } catch (err) {
      setError('Failed to load research waiting for review: ' + err.message);
      setQueue([]);
      setTotal(0);
    } finally {
      setLoading(false);
    }
  }, [scope, reviewCampaignId]);

  const loadAccounts = useCallback(async () => {
    setLoading(true);
    setError('');
    try {
      const r = await apiFetch(`/accounts/research-review?scope=${scope}&limit=50&offset=0`);
      setAccountItems(r.research || []);
      setAccountTotal(r.total || 0);
      setAccountCount(r.total || 0);
    } catch (err) {
      setError('Failed to load company research waiting for review: ' + err.message);
      setAccountItems([]);
      setAccountTotal(0);
    } finally {
      setLoading(false);
    }
  }, [scope]);

  // Count only, for the Accounts tab label while another tab is open.
  const loadAccountCount = useCallback(async () => {
    try {
      const r = await apiFetch(`/accounts/research-review?scope=${scope}&limit=1&offset=0`);
      setAccountCount(r.total || 0);
    } catch {
      setAccountCount(null);
    }
  }, [scope]);

  useEffect(() => {
    setSelected(new Set());
    setBulkResult(null);
    if (mode === 'review') loadReview();
    else if (mode === 'accounts') loadAccounts();
    else if (campaignId) loadQueue(campaignId);
  }, [mode, campaignId, loadQueue, loadReview, loadAccounts]);

  useEffect(() => {
    if (mode !== 'accounts') loadAccountCount();
  }, [mode, loadAccountCount]);

  const reload = () => {
    setSelected(new Set());
    if (mode === 'review') return loadReview();
    if (mode === 'accounts') return loadAccounts();
    return loadQueue(campaignId);
  };

  // Drop the current card locally (after approve / reject / disqualify).
  const removeCurrent = () => {
    const id = queue[idx]?.id;
    setQueue(q => q.filter((_, i) => i !== idx));
    setTotal(t => Math.max(0, t - 1));
    if (id != null) setSelected(sel => { if (!sel.has(id)) return sel; const n = new Set(sel); n.delete(id); return n; });
    if (mode === 'review') {
      setCounts(c => c ? { ...c, ready_for_review: Math.max(0, (c.ready_for_review || 0) - 1) } : c);
    }
  };

  // A company's research was approved: every loaded card at that company
  // stops asking for it, without a refetch.
  const markAccountApproved = (accountId, researchId) => {
    if (!accountId) return;
    setQueue(q => q.map(p => (p.accountId === accountId && p.accountResearchReview)
      ? { ...p, accountResearchReview: { ...p.accountResearchReview, pending: null, approvedResearchId: researchId, rejected: null, needsAccountApproval: false } }
      : p));
    setAccountCount(c => (c ? Math.max(0, c - 1) : c));
  };

  const showFlash = (type, msg, ms = 3000) => {
    setFlash({ type, msg });
    setTimeout(() => setFlash(null), ms);
  };

  const handleApprove = async (payload) => {
    const prospect = queue[idx];
    try {
      const out = await apiFetch(`/prospects/${prospect.id}/approve-research`, {
        method: 'POST',
        body: JSON.stringify(payload),
      });
      if (out?.accountResearchApproved) markAccountApproved(prospect.accountId, out.accountResearchApproved);
      const name = `${prospect.firstName} ${prospect.lastName}`;
      if (out?.warning) showFlash('warning', `${name} approved. ${out.warning}`, 6000);
      else showFlash('success', out?.accountResearchApproved ? `${name} and their company's research approved` : `${name} approved`);
      // Remove approved prospect from the queue locally; don't refetch.
      removeCurrent();
      // idx stays the same → naturally points at the next prospect, or to the
      // end if we just removed the last one.
      if (idx >= queue.length - 1) {
        // We're at the end now; if there are more on the server, refetch.
        if (total > queue.length) reload();
      }
    } catch (err) {
      if (err.code === 'ACCOUNT_RESEARCH_PENDING') {
        // Company research arrived after this list loaded: refetch so the
        // card shows it with "Approve both".
        showFlash('error', err.message, 6000);
        reload();
        return;
      }
      showFlash('error', 'Approve failed: ' + err.message);
    }
  };

  // "Approve company only" from a prospect card: the card stays, now free to
  // be approved on its own.
  const handleApproveAccountOnly = async (researchId, accountId) => {
    try {
      const out = await apiFetch(`/accounts/research/${researchId}/approve`, { method: 'POST' });
      markAccountApproved(accountId, researchId);
      const n = out?.signalsPublished || 0;
      showFlash('success', `Company research approved · ${n} signal${n === 1 ? '' : 's'} published`);
      return true;
    } catch (err) {
      showFlash('error', 'Approve failed: ' + err.message);
      if (err.code === 'NOT_AWAITING_REVIEW') reload();
      return false;
    }
  };

  const handleDisqualify = async (reason) => {
    const prospect = queue[idx];
    if (!window.confirm(`Disqualify ${prospect.firstName} ${prospect.lastName}? They will be removed from outreach.`)) return;
    try {
      await apiFetch(`/prospects/${prospect.id}/stage`, {
        method: 'POST',
        body: JSON.stringify({ stage: 'disqualified', reasonCode: reason || 'other' }),
      });
      showFlash('success', `${prospect.firstName} ${prospect.lastName} disqualified`);
      removeCurrent();
    } catch (err) {
      showFlash('error', 'Disqualify failed: ' + err.message);
    }
  };

  // Reject the research (not the prospect) — step 1.1b. Returns true on
  // success so the card can close its reason box.
  const handleRejectResearch = async (reason) => {
    const prospect = queue[idx];
    try {
      await apiFetch(`/prospects/${prospect.id}/reject-research`, {
        method: 'POST',
        body: JSON.stringify({ reason }),
      });
      showFlash('success', `Research for ${prospect.firstName} ${prospect.lastName} rejected — they stay in ${prospect.stage === 'research' ? 'Research' : 'Target'}`);
      removeCurrent();
      return true;
    } catch (err) {
      showFlash('error', 'Reject failed: ' + err.message);
      return false;
    }
  };

  // ── Bulk (prospects) ──────────────────────────────────────────────────────
  const bulkApproveProspects = async (alsoApproveAccounts) => {
    const ids = [...selected];
    try {
      const out = await apiFetch('/prospects/research-review/bulk-approve', {
        method: 'POST', body: JSON.stringify({ prospectIds: ids, alsoApproveAccounts }),
      });
      setBulkResult({
        type: 'success',
        lines: [
          `${out.approved?.length || 0} approved` +
            (out.accountsApproved?.length ? ` · ${out.accountsApproved.length} company research approved with them` : ''),
          out.warnings?.length ? `${out.warnings.length} approved although their company's research was rejected` : null,
          out.skipped?.length ? `${out.skipped.length} skipped: ${skipSummary(out.skipped)}` : null,
        ].filter(Boolean),
      });
      await reload();
      loadAccountCount();
    } catch (err) {
      setBulkResult({ type: 'error', lines: ['Bulk approve failed: ' + err.message] });
    }
  };

  const bulkRejectProspects = async (reason) => {
    const ids = [...selected];
    try {
      const out = await apiFetch('/prospects/research-review/bulk-reject', {
        method: 'POST', body: JSON.stringify({ prospectIds: ids, reason }),
      });
      setBulkResult({
        type: 'success',
        lines: [
          `Research rejected for ${out.rejected?.length || 0} — they stay where they are`,
          out.skipped?.length ? `${out.skipped.length} skipped: ${skipSummary(out.skipped)}` : null,
        ].filter(Boolean),
      });
      await reload();
      return true;
    } catch (err) {
      setBulkResult({ type: 'error', lines: ['Bulk reject failed: ' + err.message] });
      return false;
    }
  };

  // ── Company research (Accounts tab) ───────────────────────────────────────
  const dropAccountItems = (researchIds) => {
    const gone = new Set(researchIds);
    setAccountItems(list => list.filter(r => !gone.has(r.id)));
    setAccountTotal(t => Math.max(0, t - gone.size));
    setAccountCount(c => (c == null ? c : Math.max(0, c - gone.size)));
    setSelected(sel => { const n = new Set(sel); researchIds.forEach(id => n.delete(id)); return n; });
  };

  const approveAccount = async (item) => {
    try {
      const out = await apiFetch(`/accounts/research/${item.id}/approve`, { method: 'POST' });
      const n = out?.signalsPublished || 0;
      showFlash('success', `${item.accountName} research approved · ${n} signal${n === 1 ? '' : 's'} published`);
      dropAccountItems([item.id]);
    } catch (err) {
      showFlash('error', 'Approve failed: ' + err.message);
      if (err.code === 'NOT_AWAITING_REVIEW') loadAccounts();
    }
  };

  const rejectAccount = async (item, reason) => {
    try {
      await apiFetch(`/accounts/research/${item.id}/reject`, { method: 'POST', body: JSON.stringify({ reason }) });
      showFlash('success', `${item.accountName} research rejected — its signals were not published`);
      dropAccountItems([item.id]);
      return true;
    } catch (err) {
      showFlash('error', 'Reject failed: ' + err.message);
      if (err.code === 'NOT_AWAITING_REVIEW') loadAccounts();
      return false;
    }
  };

  const bulkApproveAccounts = async () => {
    try {
      const out = await apiFetch('/accounts/research/bulk-approve', {
        method: 'POST', body: JSON.stringify({ researchIds: [...selected] }),
      });
      const published = (out.approved || []).reduce((a, r) => a + (r.signalsPublished || 0), 0);
      setBulkResult({
        type: 'success',
        lines: [
          `${out.approved?.length || 0} approved · ${published} signal${published === 1 ? '' : 's'} published`,
          out.skipped?.length ? `${out.skipped.length} skipped: ${skipSummary(out.skipped)}` : null,
        ].filter(Boolean),
      });
      await loadAccounts();
      setSelected(new Set());
    } catch (err) {
      setBulkResult({ type: 'error', lines: ['Bulk approve failed: ' + err.message] });
    }
  };

  const bulkRejectAccounts = async (reason) => {
    try {
      const out = await apiFetch('/accounts/research/bulk-reject', {
        method: 'POST', body: JSON.stringify({ researchIds: [...selected], reason }),
      });
      setBulkResult({
        type: 'success',
        lines: [
          `${out.rejected?.length || 0} rejected — their signals were not published`,
          out.skipped?.length ? `${out.skipped.length} skipped: ${skipSummary(out.skipped)}` : null,
        ].filter(Boolean),
      });
      await loadAccounts();
      setSelected(new Set());
      return true;
    } catch (err) {
      setBulkResult({ type: 'error', lines: ['Bulk reject failed: ' + err.message] });
      return false;
    }
  };

  const toggleSelected = (id) => setSelected(sel => {
    const n = new Set(sel);
    if (n.has(id)) n.delete(id); else n.add(id);
    return n;
  });
  const setAllSelected = (ids, on) => setSelected(on ? new Set(ids) : new Set());

  const current = queue[idx];
  const remaining = queue.length - idx;

  return (
    <div className="pv-research-queue" style={{ padding: '14px 0', maxWidth: 860, margin: '0 auto' }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 12, marginBottom: 16, flexWrap: 'wrap' }}>
        <h3 style={{ margin: 0, fontSize: 18, color: '#1A3A5C' }}>🔬 Research Queue</h3>
        <div style={{ display: 'inline-flex', border: '1px solid #d1d5db', borderRadius: 6, overflow: 'hidden' }}>
          {[['review', 'Ready for review'], ['accounts', 'Companies'], ['target', 'All targets']].map(([k, label]) => (
            <button
              key={k}
              onClick={() => setMode(k)}
              aria-pressed={mode === k}
              style={{
                padding: '5px 12px', fontSize: 12, fontWeight: 600, border: 'none',
                background: mode === k ? '#1A3A5C' : '#fff',
                color:      mode === k ? '#fff' : '#374151',
                cursor: 'pointer',
              }}
            >
              {label}
              {k === 'review' && counts?.ready_for_review ? ` (${counts.ready_for_review})` : ''}
              {k === 'accounts' && accountCount ? ` (${accountCount})` : ''}
            </button>
          ))}
        </div>
        {mode === 'review' || mode === 'accounts' ? (
          <>
            <select
              value={scope}
              onChange={e => setScope(e.target.value)}
              style={{ fontSize: 13, padding: '5px 8px', borderRadius: 5, border: '1px solid #d1d5db' }}
            >
              {/* Companies: "mine" = research Claude saved acting as you. */}
              <option value="mine">{mode === 'accounts' ? 'Saved for me' : 'My prospects'}</option>
              <option value="all">Everyone's</option>
            </select>
            {mode === 'review' && (
              <select
                value={reviewCampaignId}
                onChange={e => setReviewCampaignId(e.target.value ? parseInt(e.target.value, 10) : '')}
                style={{ fontSize: 13, padding: '5px 8px', borderRadius: 5, border: '1px solid #d1d5db' }}
              >
                <option value="">All campaigns</option>
                {campaigns.map(c => (
                  <option key={c.id} value={c.id}>{c.name}</option>
                ))}
              </select>
            )}
          </>
        ) : (
          <select
            value={campaignId || ''}
            onChange={e => setCampaignId(parseInt(e.target.value, 10))}
            style={{ fontSize: 13, padding: '5px 8px', borderRadius: 5, border: '1px solid #d1d5db' }}
          >
            <option value="">— Pick a campaign —</option>
            {campaigns.map(c => (
              <option key={c.id} value={c.id}>{c.name}</option>
            ))}
          </select>
        )}
        {mode !== 'accounts' && total > 0 && (
          <span style={{
            fontSize: 12, color: '#6b7280',
            background: '#f3f4f6', padding: '3px 10px', borderRadius: 12,
          }}>
            {remaining} of {total} pending
          </span>
        )}
        {mode === 'accounts' && accountTotal > 0 && (
          <span style={{ fontSize: 12, color: '#6b7280', background: '#f3f4f6', padding: '3px 10px', borderRadius: 12 }}>
            {accountTotal} waiting
          </span>
        )}
      </div>

      {mode === 'review' && counts && (counts.queued + counts.researching + counts.failed) > 0 && (
        <div style={{ fontSize: 12, color: '#6b7280', marginBottom: 10 }}>
          In the pipeline: {counts.queued} waiting to run
          {/* Step 1.4: held until the extension captures their LinkedIn profile. */}
          {counts.awaiting_capture
            ? <> ({counts.awaiting_capture} waiting for a LinkedIn capture — open the GoWarm extension → Capture queue)</>
            : null}
          {' · '}{counts.researching} researching now
          {counts.failed ? <> · <span style={{ color: '#991b1b' }}>{counts.failed} failed</span> (re-flag them from the prospect panel)</> : null}
          {' · '}
          <button onClick={reload} style={{ background: 'none', border: 'none', padding: 0, color: '#4F46E5', cursor: 'pointer', fontSize: 12 }}>
            ↻ Refresh
          </button>
        </div>
      )}

      {flash && (
        <div style={{
          padding: '6px 12px', borderRadius: 6, fontSize: 13, marginBottom: 12,
          background: flash.type === 'error' ? '#fef2f2' : flash.type === 'warning' ? '#fffbeb' : '#ecfdf5',
          color:      flash.type === 'error' ? '#991b1b' : flash.type === 'warning' ? '#92400e' : '#065f46',
          border: '1px solid ' + (flash.type === 'error' ? '#fecaca' : flash.type === 'warning' ? '#fde68a' : '#a7f3d0'),
        }}>{flash.msg}</div>
      )}

      {bulkResult && (
        <div style={{
          display: 'flex', alignItems: 'flex-start', gap: 8,
          padding: '8px 12px', borderRadius: 6, fontSize: 13, marginBottom: 12,
          background: bulkResult.type === 'error' ? '#fef2f2' : '#f0f9ff',
          color:      bulkResult.type === 'error' ? '#991b1b' : '#0c4a6e',
          border: '1px solid ' + (bulkResult.type === 'error' ? '#fecaca' : '#bae6fd'),
        }}>
          <div style={{ flex: 1 }}>{bulkResult.lines.map((l, i) => <div key={i}>{l}</div>)}</div>
          <button onClick={() => setBulkResult(null)} aria-label="Dismiss" style={{ background: 'none', border: 'none', cursor: 'pointer', color: 'inherit', fontSize: 14 }}>×</button>
        </div>
      )}

      {loading ? (
        <div style={{ padding: 32, textAlign: 'center', color: '#6b7280' }}>Loading…</div>
      ) : error ? (
        <div style={{ padding: 16, color: '#991b1b', fontSize: 13 }}>{error}</div>
      ) : mode === 'accounts' ? (
        accountItems.length === 0 ? (
          <EmptyState campaignId={campaignId} mode={mode} />
        ) : (
          <>
            <BulkBar
              kind="accounts"
              count={selected.size}
              allIds={accountItems.map(r => r.id)}
              selected={selected}
              onSelectAll={setAllSelected}
              onApprove={bulkApproveAccounts}
              onReject={bulkRejectAccounts}
            />
            <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
              {accountItems.map(item => (
                <AccountReviewCard
                  key={item.id}
                  item={item}
                  checked={selected.has(item.id)}
                  onToggle={() => toggleSelected(item.id)}
                  onApprove={() => approveAccount(item)}
                  onReject={(reason) => rejectAccount(item, reason)}
                />
              ))}
            </div>
            {accountTotal > accountItems.length && (
              <div style={{ fontSize: 12, color: '#6b7280', marginTop: 10 }}>
                Showing {accountItems.length} of {accountTotal}. Approve or reject these to see the rest.
              </div>
            )}
          </>
        )
      ) : !current ? (
        <EmptyState campaignId={campaignId} mode={mode} />
      ) : (
        <>
          {mode === 'review' && (
            <SelectionPanel
              queue={queue}
              idx={idx}
              selected={selected}
              onToggle={toggleSelected}
              onSelectAll={setAllSelected}
              onJump={setIdx}
              onApprove={bulkApproveProspects}
              onReject={bulkRejectProspects}
            />
          )}
          <ProspectCard
            key={current.id}
            prospect={current}
            onApprove={handleApprove}
            onApproveAccountOnly={handleApproveAccountOnly}
            onDisqualify={handleDisqualify}
            onRejectResearch={handleRejectResearch}
          />
        </>
      )}
    </div>
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Bulk selection (2026_148). The review flow stays one card at a time; this
// collapsible list over the loaded page is how a reviewer takes many at once.
// Bulk approve sends no researcher note — anyone who wants to add one uses
// the card.
// ─────────────────────────────────────────────────────────────────────────────
function SelectionPanel({ queue, idx, selected, onToggle, onSelectAll, onJump, onApprove, onReject }) {
  const [open, setOpen] = useState(false);
  const allIds = queue.map(p => p.id);
  return (
    <div style={{ border: '1px solid #e5e7eb', borderRadius: 8, marginBottom: 12, background: '#fff' }}>
      <button
        onClick={() => setOpen(o => !o)}
        style={{
          width: '100%', textAlign: 'left', padding: '8px 12px', background: 'none', border: 'none',
          cursor: 'pointer', fontSize: 12, fontWeight: 600, color: '#4F46E5',
        }}
      >
        {open ? '▾' : '▸'} Select several ({queue.length} loaded{selected.size ? ` · ${selected.size} selected` : ''})
      </button>
      {open && (
        <div style={{ padding: '0 12px 12px' }}>
          <BulkBar
            kind="prospects"
            count={selected.size}
            allIds={allIds}
            selected={selected}
            onSelectAll={onSelectAll}
            onApprove={onApprove}
            onReject={onReject}
            selectedNeedAccount={queue.some(p => selected.has(p.id) && p.accountResearchReview?.needsAccountApproval)}
          />
          <div style={{ maxHeight: 260, overflowY: 'auto', border: '1px solid #f1f5f9', borderRadius: 6 }}>
            {queue.map((p, i) => {
              const ai = p.researchMeta?.ai_research || null;
              const review = p.accountResearchReview || null;
              return (
                <div key={p.id} style={{
                  display: 'flex', alignItems: 'center', gap: 8, padding: '5px 8px', fontSize: 12,
                  background: i === idx ? '#EEF2FF' : 'transparent', borderBottom: '1px solid #f8fafc',
                }}>
                  <input type="checkbox" checked={selected.has(p.id)} onChange={() => onToggle(p.id)} />
                  <button
                    onClick={() => onJump(i)}
                    title="Open this card"
                    style={{ background: 'none', border: 'none', padding: 0, cursor: 'pointer', fontSize: 12, fontWeight: 600, color: '#1A3A5C' }}
                  >
                    {p.firstName} {p.lastName}
                  </button>
                  <span style={{ color: '#6b7280', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                    {[p.title, p.companyName].filter(Boolean).join(' · ')}
                  </span>
                  <span style={{ flex: 1 }} />
                  {ai?.provider === 'claude_mcp' && <Pill text="Claude" bg="#EEF2FF" fg="#4338CA" />}
                  {review?.needsAccountApproval && <Pill text="Company research waiting" bg="#FEF3C7" fg="#92400E" />}
                  {review?.rejected && !review?.approvedResearchId && <Pill text="Company research rejected" bg="#FEE2E2" fg="#991B1B" />}
                </div>
              );
            })}
          </div>
        </div>
      )}
    </div>
  );
}

// Select-all, Approve selected, Reject selected (one reason for all).
function BulkBar({ kind, count, allIds, selected, onSelectAll, onApprove, onReject, selectedNeedAccount = false }) {
  const [alsoAccounts, setAlsoAccounts] = useState(true);
  const [rejecting, setRejecting] = useState(false);
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const allOn = allIds.length > 0 && allIds.every(id => selected.has(id));

  const run = async (fn) => {
    setBusy(true);
    try { return await fn(); } finally { setBusy(false); }
  };
  const approve = () => run(() => (kind === 'prospects' ? onApprove(alsoAccounts) : onApprove()));
  const reject = () => run(async () => {
    const ok = await onReject(reason.trim());
    if (ok) { setRejecting(false); setReason(''); }
  });

  return (
    <div style={{ marginBottom: 10 }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 10, flexWrap: 'wrap' }}>
        <label style={{ display: 'inline-flex', alignItems: 'center', gap: 6, fontSize: 12, color: '#374151', cursor: 'pointer' }}>
          <input type="checkbox" checked={allOn} onChange={e => onSelectAll(allIds, e.target.checked)} />
          Select all
        </label>
        {kind === 'prospects' && (
          <label
            title="When a selected prospect's company has research from Claude waiting, approve it with them. Untick to skip those prospects instead."
            style={{ display: 'inline-flex', alignItems: 'center', gap: 6, fontSize: 12, color: '#374151', cursor: 'pointer' }}
          >
            <input type="checkbox" checked={alsoAccounts} onChange={e => setAlsoAccounts(e.target.checked)} />
            Also approve their company research
          </label>
        )}
        <span style={{ flex: 1 }} />
        <button
          onClick={approve}
          disabled={busy || count === 0}
          style={smallBtn('#10b981', busy || count === 0)}
        >
          {busy && !rejecting ? 'Working…' : `✓ Approve selected (${count})`}
        </button>
        <button
          onClick={() => setRejecting(r => !r)}
          disabled={busy || count === 0}
          style={smallBtnOutline('#92400E', '#FCD34D', busy || count === 0)}
        >
          ↺ Reject selected…
        </button>
      </div>
      {kind === 'prospects' && selectedNeedAccount && (
        <div style={{ fontSize: 11, color: alsoAccounts ? '#6b7280' : '#92400E', marginTop: 4 }}>
          {alsoAccounts
            ? 'Some selected prospects have company research waiting; it will be approved with them (its signals publish).'
            : 'Some selected prospects have company research waiting; they will be skipped.'}
        </div>
      )}
      {rejecting && (
        <div style={{ marginTop: 8, padding: 10, background: '#FFFBEB', border: '1px solid #FDE68A', borderRadius: 6 }}>
          <textarea
            value={reason}
            onChange={e => setReason(e.target.value)}
            rows={2}
            maxLength={1000}
            placeholder={`What was wrong with the research? (required — one reason for all ${count})`}
            style={{ width: '100%', boxSizing: 'border-box', fontSize: 13, padding: '6px 8px', border: '1px solid #d1d5db', borderRadius: 5, fontFamily: 'inherit', resize: 'vertical' }}
          />
          <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8, marginTop: 6 }}>
            <button onClick={() => { setRejecting(false); setReason(''); }} disabled={busy} style={smallBtnOutline('#374151', '#d1d5db', busy)}>
              Cancel
            </button>
            <button onClick={reject} disabled={busy || !reason.trim()} style={smallBtn('#B45309', busy || !reason.trim())}>
              {busy ? 'Rejecting…' : `Reject ${count}`}
            </button>
          </div>
        </div>
      )}
    </div>
  );
}

// One company's research waiting for review (Companies tab).
function AccountReviewCard({ item, checked, onToggle, onApprove, onReject }) {
  const [rejecting, setRejecting] = useState(false);
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const signals = item.signals || [];

  const run = async (fn) => {
    setBusy(true);
    try { return await fn(); } finally { setBusy(false); }
  };

  return (
    <div style={{ background: '#fff', border: '1px solid ' + (checked ? '#a5b4fc' : '#e5e7eb'), borderRadius: 10, padding: 16 }}>
      <div style={{ display: 'flex', alignItems: 'flex-start', gap: 10 }}>
        <input type="checkbox" checked={checked} onChange={onToggle} style={{ marginTop: 4 }} />
        <div style={{ flex: 1, minWidth: 0 }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
            <span style={{ fontSize: 16, fontWeight: 700, color: '#1A3A5C' }}>{item.accountName}</span>
            {item.accountDomain && <span style={{ fontSize: 12, color: '#6b7280' }}>{item.accountDomain}</span>}
            <Pill text="Claude" bg="#EEF2FF" fg="#4338CA" />
            {item.replacesApprovedResearchId && <Pill text="Replaces approved research" bg="#F1F5F9" fg="#334155" />}
          </div>
          <div style={{ fontSize: 11, color: '#6b7280', marginTop: 2 }}>
            Saved {formatRelative(item.createdAt) || ''}{item.createdBy ? ` · acting as ${item.createdBy}` : ''}
            {item.prospectsWaiting ? ` · ${item.prospectsWaiting} prospect${item.prospectsWaiting === 1 ? '' : 's'} waiting for review` : ''}
          </div>
          <div style={{ fontSize: 13, color: '#1f2937', whiteSpace: 'pre-wrap', lineHeight: 1.5, marginTop: 8, maxHeight: 220, overflowY: 'auto' }}>
            {item.brief}
          </div>
          <SignalList signals={signals} sources={item.sources} />
          <SourceChips sources={item.sources} />
          <div style={{ fontSize: 11, color: '#6b7280', marginTop: 8 }}>
            Approving publishes {signals.length ? `${signals.length} signal${signals.length === 1 ? '' : 's'}` : 'its signals'} to the account
            and copies the brief into the account's research notes. Rejecting publishes nothing.
          </div>
        </div>
      </div>

      <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8, marginTop: 12, paddingTop: 12, borderTop: '1px solid #f1f5f9' }}>
        <button onClick={() => setRejecting(r => !r)} disabled={busy} style={smallBtnOutline('#92400E', '#FCD34D', busy)}>
          ↺ Reject research
        </button>
        <button onClick={() => run(onApprove)} disabled={busy} style={smallBtn('#10b981', busy)}>
          {busy && !rejecting ? 'Approving…' : '✓ Approve research'}
        </button>
      </div>
      {rejecting && (
        <div style={{ marginTop: 10, padding: 10, background: '#FFFBEB', border: '1px solid #FDE68A', borderRadius: 6 }}>
          <textarea
            value={reason}
            onChange={e => setReason(e.target.value)}
            rows={2}
            maxLength={1000}
            placeholder="What was wrong with the research? (required)"
            style={{ width: '100%', boxSizing: 'border-box', fontSize: 13, padding: '6px 8px', border: '1px solid #d1d5db', borderRadius: 5, fontFamily: 'inherit', resize: 'vertical' }}
          />
          <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8, marginTop: 6 }}>
            <button onClick={() => { setRejecting(false); setReason(''); }} disabled={busy} style={smallBtnOutline('#374151', '#d1d5db', busy)}>
              Cancel
            </button>
            <button
              onClick={() => run(async () => { const ok = await onReject(reason.trim()); if (ok) { setRejecting(false); setReason(''); } })}
              disabled={busy || !reason.trim()}
              style={smallBtn('#B45309', busy || !reason.trim())}
            >
              {busy ? 'Rejecting…' : 'Reject research'}
            </button>
          </div>
        </div>
      )}
    </div>
  );
}

function Pill({ text, bg, fg }) {
  return (
    <span style={{ fontSize: 10, fontWeight: 700, padding: '1px 6px', borderRadius: 4, background: bg, color: fg, whiteSpace: 'nowrap' }}>
      {text}
    </span>
  );
}

function smallBtn(bg, disabled) {
  return {
    padding: '6px 12px', fontSize: 12, fontWeight: 600, border: 'none', borderRadius: 6,
    background: disabled ? '#d1d5db' : bg, color: '#fff', cursor: disabled ? 'default' : 'pointer',
  };
}

function smallBtnOutline(fg, border, disabled) {
  return {
    padding: '6px 12px', fontSize: 12, fontWeight: 600, borderRadius: 6,
    background: '#fff', color: fg, border: `1px solid ${border}`,
    cursor: disabled ? 'default' : 'pointer', opacity: disabled ? 0.6 : 1,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// ProspectCard — the per-prospect editor.
//
// Three approval modes, all available from one form:
//   • Blank note  → skill auto-picks hook from LinkedIn + account enrichment.
//   • Note typed  → skill receives note as additional context; chooses freely.
//   • Note + "Use this as the hook" checked → skill MUST anchor on the note.
//
// The Approve button is always enabled. The LinkedIn capture badge is
// informational — researchers can leave the queue, run the Chrome extension
// on the LinkedIn profile, and come back; the badge updates on next queue
// refresh. The badge never blocks approval.
// ─────────────────────────────────────────────────────────────────────────────
function ProspectCard({ prospect, onApprove, onApproveAccountOnly, onDisqualify, onRejectResearch }) {
  const [summary,  setSummary]  = useState('');
  const [rejecting,    setRejecting]    = useState(false);
  const [rejectReason, setRejectReason] = useState('');
  const [category, setCategory] = useState('researcher_override');
  const [source,   setSource]   = useState('');
  const [override, setOverride] = useState(false);
  const [busy,     setBusy]     = useState(false);

  // Pre-populate from existing research_meta when re-editing an already-approved.
  // When meta exists, we restore everything — including the override flag.
  // For first-time edits the category defaults to researcher_override
  // (the most honest default when there's no recorded category).
  useEffect(() => {
    const meta = prospect.researchMeta || {};
    // When research_notes holds AI research (meta.ai_research), don't put it
    // in the note box: approving would send the AI's bullets to the email
    // skill as if a person had written the hook. The AI research is shown
    // separately above; the reviewer can copy the pitch angle in on purpose.
    setSummary(meta.signal_summary || (meta.ai_research ? '' : prospect.researchNotes) || '');
    setCategory(meta.signal_category || 'researcher_override');
    setSource(meta.signal_source_url || '');
    setOverride(meta.signal_override === true);
  }, [prospect.id]);   // eslint-disable-line react-hooks/exhaustive-deps

  const hasNote = summary.trim().length > 0;

  // When the user types into an empty box, the checkbox becomes enabled but
  // stays unchecked. When they clear the box, the override flag silently
  // resets so it doesn't get submitted alongside an empty summary.
  useEffect(() => {
    if (!hasNote && override) setOverride(false);
  }, [hasNote, override]);

  const ai = prospect.researchMeta?.ai_research || null;
  const canReject = ['ready_for_review', 'failed'].includes(prospect.researchStatus);
  // Research Claude saved through the GoWarm MCP tools (2026_148).
  const fromClaude = ai?.provider === 'claude_mcp';
  const accountReview = prospect.accountResearchReview || null;
  // Company research from Claude waiting, none approved yet: approving the
  // prospect alone would be refused (ACCOUNT_RESEARCH_PENDING).
  const needsAccount = !!accountReview?.needsAccountApproval;
  const accountRejected = !!(accountReview?.rejected && !accountReview?.approvedResearchId);
  const drafts = prospect.agentDrafts && typeof prospect.agentDrafts === 'object' ? prospect.agentDrafts : null;
  const [accountBusy, setAccountBusy] = useState(false);

  const approveAccountOnly = async () => {
    if (!accountReview?.pending) return;
    setAccountBusy(true);
    try {
      await onApproveAccountOnly(accountReview.pending.id, prospect.accountId);
    } finally {
      setAccountBusy(false);
    }
  };

  const submitReject = async () => {
    if (!rejectReason.trim()) return;
    setBusy(true);
    try {
      const ok = await onRejectResearch(rejectReason.trim());
      if (ok) { setRejecting(false); setRejectReason(''); }
    } finally {
      setBusy(false);
    }
  };

  const approve = async () => {
    setBusy(true);
    try {
      await onApprove({
        // Send nulls (not empty strings) when blank — keeps research_meta
        // honest and lets the backend distinguish "no note" from "empty note".
        signalSummary:   hasNote ? summary : null,
        signalCategory:  hasNote ? category : null,
        signalSourceUrl: hasNote && source.trim() ? source.trim() : null,
        signalOverride:  hasNote && override,
        // The card shows the company research, so approving here is the
        // reviewer's "approve both".
        alsoApproveAccount: needsAccount,
      });
    } finally {
      setBusy(false);
    }
  };

  // LinkedIn capture status — green badge when a linkedin_profiles row exists,
  // amber prompt-to-capture badge when not. The data comes from the queue
  // endpoint (linkedinCapturedAt joined from linkedin_profiles).
  const captureAt   = prospect.linkedinCapturedAt;
  const activityAt  = prospect.linkedinActivityCapturedAt;
  const captureRel  = formatRelative(captureAt);
  const activityRel = formatRelative(activityAt);

  return (
    <div style={{
      background: '#fff', border: '1px solid #e5e7eb', borderRadius: 10,
      padding: 18,
    }}>
      {/* Header */}
      <div style={{ display: 'flex', alignItems: 'flex-start', gap: 14, marginBottom: 14 }}>
        <div style={{ flex: 1 }}>
          <div style={{ fontSize: 17, fontWeight: 700, color: '#1A3A5C' }}>
            {prospect.firstName} {prospect.lastName}
          </div>
          <div style={{ fontSize: 13, color: '#374151', marginTop: 2 }}>
            {prospect.title}{prospect.companyName ? ` · ${prospect.companyName}` : ''}
          </div>
          {prospect.companyIndustry && (
            <div style={{ fontSize: 11, color: '#9ca3af', marginTop: 2 }}>{prospect.companyIndustry}</div>
          )}

          {/* LinkedIn capture badge */}
          <div style={{ marginTop: 10 }}>
            {captureAt ? (
              <span
                title={`Captured via Chrome extension${activityAt ? ` · activity ${activityRel}` : ''}`}
                style={{
                  display: 'inline-flex', alignItems: 'center', gap: 6,
                  fontSize: 11, fontWeight: 600,
                  padding: '3px 9px', borderRadius: 999,
                  background: '#ecfdf5', color: '#047857',
                  border: '1px solid #a7f3d0',
                }}
              >
                ✓ LinkedIn captured · {captureRel}
                {activityAt && (
                  <span style={{ color: '#059669', fontWeight: 500 }}>
                    · {activityRel} activity
                  </span>
                )}
              </span>
            ) : (
              <span
                title="No LinkedIn capture yet — use the GoWarmCRM Chrome extension on their profile to capture about/experience/activity"
                style={{
                  display: 'inline-flex', alignItems: 'center', gap: 6,
                  fontSize: 11, fontWeight: 600,
                  padding: '3px 9px', borderRadius: 999,
                  background: '#fef3c7', color: '#92400e',
                  border: '1px solid #fcd34d',
                }}
              >
                ⚠ No LinkedIn capture — extension recommended
              </span>
            )}
          </div>
          {(prospect.approachRole || prospect.linkedinStatus) && (
            <div style={{ display: 'flex', alignItems: 'center', gap: 8, marginTop: 8, flexWrap: 'wrap' }}>
              {prospect.approachRole && (
                <span
                  title="How Claude suggests approaching this person"
                  style={{ fontSize: 11, fontWeight: 600, padding: '2px 8px', borderRadius: 999, background: '#F5F3FF', color: '#6D28D9', border: '1px solid #DDD6FE' }}
                >
                  {ROLE_LABEL[prospect.approachRole] || prospect.approachRole}
                </span>
              )}
              <LinkedinLink p={prospect} />
              {/* Hidden once a profile URL is on the record — 2026_149 then
                  marks it verified, and an older row shouldn't nag. */}
              {prospect.linkedinStatus === 'search' && !/linkedin\.com\/in\//i.test(prospect.linkedinUrl || '') && (
                <span style={{ fontSize: 11, color: '#92400e' }}>
                  Claude couldn't confirm their profile — set the LinkedIn URL before adding them to a campaign.
                </span>
              )}
            </div>
          )}
        </div>
        {prospect.linkedinUrl && (
          <a
            href={prospect.linkedinUrl}
            target="_blank"
            rel="noreferrer"
            style={{
              fontSize: 12, fontWeight: 600,
              padding: '7px 12px', borderRadius: 6,
              background: '#0a66c2', color: '#fff', textDecoration: 'none',
            }}
          >
            🔗 Open LinkedIn ↗
          </a>
        )}
      </div>

      {/* AI research (step 1.1b) — what the reviewer is signing off on */}
      {ai && (
        <div style={{
          background: '#F8FAFF', border: '1px solid #E0E7FF', borderRadius: 8,
          padding: '12px 14px', marginBottom: 14,
        }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8, marginBottom: 8, flexWrap: 'wrap' }}>
            <span style={{ fontSize: 12, fontWeight: 700, color: '#3730A3' }}>{fromClaude ? '🤖 Research from Claude' : '🤖 AI research'}</span>
            <span style={{ fontSize: 11, color: '#6b7280' }}>
              {fromClaude ? 'Claude' : (ai.model || 'AI')}
              {ai.generated_at ? ` · ${formatRelative(ai.generated_at)}` : ''}
              {/* Claude's research is saved directly, not flagged into the
                  server pipeline, and doesn't use the LinkedIn capture. */}
              {!fromClaude && prospect.researchFlagSource ? ` · flagged ${FLAG_SOURCE_LABELS[prospect.researchFlagSource] || prospect.researchFlagSource}` : ''}
              {fromClaude ? '' : (ai.linkedin_used && (ai.linkedin_used.about || ai.linkedin_used.roles || ai.linkedin_used.posts)
                ? ` · used LinkedIn capture${ai.linkedin_used.posts ? ` (${ai.linkedin_used.posts} post${ai.linkedin_used.posts === 1 ? '' : 's'})` : ''}`
                : ' · no LinkedIn capture used')}
            </span>
            {prospect.createdVia === 'agent' && (
              <span style={{ fontSize: 10, fontWeight: 700, padding: '1px 6px', borderRadius: 4, background: '#EDE9FE', color: '#5B21B6' }}>
                {fromClaude ? 'Added by Claude' : 'Added by agent'}
              </span>
            )}
          </div>
          {Array.isArray(ai.bullets) && ai.bullets.length > 0 ? (
            <ul style={{ margin: '0 0 8px', paddingLeft: 18, fontSize: 13, color: '#1f2937', lineHeight: 1.5 }}>
              {ai.bullets.map((b, i) => <li key={i}>{b}</li>)}
            </ul>
          ) : (
            <div style={{ fontSize: 13, color: '#1f2937', whiteSpace: 'pre-wrap', marginBottom: 8 }}>{ai.notes_text}</div>
          )}
          {ai.pitch_angle && (
            <div style={{ fontSize: 13, color: '#1f2937', marginBottom: 4 }}>
              <strong>Pitch angle:</strong> {ai.pitch_angle}{' '}
              <button
                onClick={() => setSummary(ai.pitch_angle)}
                title="Put the pitch angle in the researcher note so the email skill gets it as context"
                style={{ background: 'none', border: 'none', padding: 0, color: '#4F46E5', cursor: 'pointer', fontSize: 12 }}
              >
                Use as note
              </button>
            </div>
          )}
          {ai.subject_line && (
            <div style={{ fontSize: 12, color: '#4b5563' }}><strong>Subject idea:</strong> {ai.subject_line}</div>
          )}
          {/* Step 1.2: topics from their LinkedIn comments/reactions. Shown
              so the reviewer signs off on them; once approved the writer may
              use them to pick an angle but never mentions or quotes them. */}
          {Array.isArray(ai.engagement_themes?.topics) && ai.engagement_themes.topics.length > 0 && (
            <div style={{ marginTop: 8 }}>
              <div style={{ fontSize: 12, color: '#4b5563', marginBottom: 4 }}>
                <strong>Background themes</strong>
                <span style={{ color: '#9ca3af' }}>
                  {' '}— from {ai.engagement_themes.item_count || 'their'} LinkedIn comment{ai.engagement_themes.item_count === 1 ? '' : 's'}/reactions.
                  The writer may use these to choose an angle; it never mentions or quotes them.
                </span>
              </div>
              <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                {ai.engagement_themes.topics.map(t => (
                  <span key={t} style={{ fontSize: 11, padding: '2px 8px', borderRadius: 999, background: '#EEF2FF', color: '#3730A3' }}>{t}</span>
                ))}
              </div>
            </div>
          )}
          {ai.crisp_pitch && (
            <details style={{ marginTop: 6 }}>
              <summary style={{ cursor: 'pointer', fontSize: 12, color: '#4F46E5' }}>Show draft pitch</summary>
              <div style={{ fontSize: 12, color: '#374151', whiteSpace: 'pre-wrap', marginTop: 4 }}>{ai.crisp_pitch}</div>
            </details>
          )}
          <SourceChips sources={prospect.prospectSources} />
        </div>
      )}

      {/* Claude's drafts (2026_148) — read-only here. Once the research is
          approved they're used by the LinkedIn steps of the sequence; the rep
          still sends each one by hand and clicks Complete. */}
      {drafts && (drafts.connection_request?.body || drafts.post_accept_message?.body) && (
        <div style={{ background: '#fff', border: '1px solid #E5E7EB', borderRadius: 8, padding: '12px 14px', marginBottom: 14 }}>
          <div style={{ fontSize: 12, fontWeight: 700, color: '#374151', marginBottom: 6 }}>✍️ Claude's LinkedIn drafts</div>
          {[['connection_request', 'Connection note'], ['post_accept_message', 'After they accept']].map(([key, label]) => (
            drafts[key]?.body ? (
              <div key={key} style={{ marginBottom: 8 }}>
                <div style={{ fontSize: 11, color: '#6b7280', marginBottom: 2 }}>
                  {label} · {drafts[key].chars ?? drafts[key].body.length} chars
                </div>
                <div style={{ fontSize: 13, color: '#1f2937', whiteSpace: 'pre-wrap', background: '#F9FAFB', borderRadius: 6, padding: '6px 8px' }}>
                  {drafts[key].body}
                </div>
              </div>
            ) : null
          ))}
          {drafts.connection_request?.rationale && (
            <div style={{ fontSize: 12, color: '#5b21b6' }}><strong>Why:</strong> {drafts.connection_request.rationale}</div>
          )}
          <div style={{ fontSize: 11, color: '#9ca3af', marginTop: 4 }}>
            Read-only. When each step comes due it appears in the approval queue to copy, send on LinkedIn and mark Complete.
          </div>
        </div>
      )}

      {/* Company research from Claude waiting for review — the order rule. */}
      {needsAccount && accountReview.pending && (
        <div style={{ background: '#FFFBEB', border: '1px solid #FCD34D', borderRadius: 8, padding: '12px 14px', marginBottom: 14 }}>
          <div style={{ fontSize: 12, fontWeight: 700, color: '#92400E' }}>
            🏢 {prospect.companyName || 'Company'} research is waiting for review
          </div>
          <div style={{ fontSize: 11, color: '#92400E', marginTop: 2 }}>
            Approve it first, or approve both with the button below. Approving publishes its signals to the account.
          </div>
          <details style={{ marginTop: 8 }} open>
            <summary style={{ cursor: 'pointer', fontSize: 12, color: '#4F46E5' }}>Company research</summary>
            <div style={{ fontSize: 13, color: '#1f2937', whiteSpace: 'pre-wrap', lineHeight: 1.5, marginTop: 6, maxHeight: 220, overflowY: 'auto' }}>
              {accountReview.pending.brief}
            </div>
            <SignalList signals={accountReview.pending.signals} sources={accountReview.pending.sources} />
            <SourceChips sources={accountReview.pending.sources} />
          </details>
          <div style={{ display: 'flex', justifyContent: 'flex-end', marginTop: 8 }}>
            <button
              onClick={approveAccountOnly}
              disabled={accountBusy || busy}
              style={{
                padding: '6px 12px', fontSize: 12, fontWeight: 600, borderRadius: 6,
                background: '#fff', color: '#166534', border: '1px solid #86efac',
                cursor: accountBusy || busy ? 'default' : 'pointer',
              }}
            >
              {accountBusy ? 'Approving…' : '✓ Approve company only'}
            </button>
          </div>
        </div>
      )}

      {accountRejected && (
        <div style={{ fontSize: 12, color: '#991b1b', background: '#fef2f2', border: '1px solid #fecaca', borderRadius: 6, padding: '8px 10px', marginBottom: 14 }}>
          ⚠ Claude's research on {prospect.companyName || 'this company'} was rejected
          {accountReview.rejected.reason ? ` ("${accountReview.rejected.reason}")` : ''}. You can still approve this prospect.
        </div>
      )}

      {/* Account research callout (read-only) */}
      {(prospect.accountResearch || prospect.accountResearchMeta) && (
        <details style={{ marginBottom: 14 }}>
          <summary style={{ cursor: 'pointer', fontSize: 12, color: '#6366f1', fontWeight: 600 }}>
            ▸ Show account-level research (read-only)
          </summary>
          <div style={{
            background: '#f5f3ff', padding: '10px 12px', borderRadius: 6, marginTop: 6,
            fontSize: 12, color: '#374151', whiteSpace: 'pre-wrap', maxHeight: 240, overflowY: 'auto',
          }}>
            {prospect.accountResearch || '(no account notes)'}
          </div>
        </details>
      )}

      {/* Researcher note (optional) */}
      <div style={{ marginBottom: 12 }}>
        <label style={{ display: 'block', fontSize: 12, fontWeight: 600, marginBottom: 4, color: '#374151' }}>
          Researcher note <span style={{ color: '#9ca3af', fontWeight: 400 }}>(optional)</span>
          <span style={{ color: '#9ca3af', fontWeight: 400, marginLeft: 6 }}>
            — leave blank to let the AI pick its own hook from the LinkedIn capture and account data
          </span>
        </label>
        <textarea
          value={summary}
          onChange={e => setSummary(e.target.value)}
          placeholder={`Optional — e.g. "Mentioned at the FleetForward panel that data fragmentation is their #1 issue." Skip entirely if there's nothing specific to add.`}
          rows={4}
          style={{
            width: '100%', fontSize: 13, padding: '8px 10px',
            border: '1px solid #d1d5db', borderRadius: 6, resize: 'vertical',
            fontFamily: 'inherit',
          }}
        />
        <div style={{ fontSize: 11, color: '#9ca3af', marginTop: 4 }}>
          {summary.length} / 4000 chars · Factual observation only — no pitch, no pain.
        </div>

        {/* Override checkbox — only meaningful when there's a note to override with. */}
        <label
          style={{
            display: 'flex', alignItems: 'flex-start', gap: 8,
            marginTop: 10,
            fontSize: 12, color: hasNote ? '#374151' : '#9ca3af',
            cursor: hasNote ? 'pointer' : 'default',
          }}
        >
          <input
            type="checkbox"
            checked={override}
            disabled={!hasNote}
            onChange={e => setOverride(e.target.checked)}
            style={{ marginTop: 2 }}
          />
          <span>
            <span style={{ fontWeight: 600 }}>Use this as the hook</span>
            <span style={{ color: '#9ca3af', fontWeight: 400, marginLeft: 6 }}>
              (overrides AI auto-detection — only check this if you're sure your note is stronger than any LinkedIn or account signal the AI might find)
            </span>
          </span>
        </label>
      </div>

      <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 10, marginBottom: 14 }}>
        <div>
          <label style={{ display: 'block', fontSize: 12, fontWeight: 600, marginBottom: 4, color: hasNote ? '#374151' : '#9ca3af' }}>
            Signal category
          </label>
          <select
            value={category}
            onChange={e => setCategory(e.target.value)}
            disabled={!hasNote}
            style={{
              width: '100%', fontSize: 13, padding: '6px 8px',
              border: '1px solid #d1d5db', borderRadius: 5,
              background: hasNote ? '#fff' : '#f9fafb',
              color: hasNote ? '#1a202c' : '#9ca3af',
            }}
          >
            {HOOK_CATEGORIES.map(opt => (
              <option key={opt.value} value={opt.value}>{opt.label}</option>
            ))}
          </select>
        </div>
        <div>
          <label style={{ display: 'block', fontSize: 12, fontWeight: 600, marginBottom: 4, color: hasNote ? '#374151' : '#9ca3af' }}>
            Source URL <span style={{ color: '#9ca3af', fontWeight: 400 }}>(optional)</span>
          </label>
          <input
            value={source}
            onChange={e => setSource(e.target.value)}
            disabled={!hasNote}
            placeholder="https://linkedin.com/posts/..."
            style={{
              width: '100%', fontSize: 13, padding: '6px 8px',
              border: '1px solid #d1d5db', borderRadius: 5,
              background: hasNote ? '#fff' : '#f9fafb',
              color: hasNote ? '#1a202c' : '#9ca3af',
            }}
          />
        </div>
      </div>

      {/* Actions */}
      <div style={{
        display: 'flex', alignItems: 'center', gap: 8,
        paddingTop: 14, borderTop: '1px solid #f1f5f9',
      }}>
        <button
          onClick={() => onDisqualify('account_not_fit')}
          disabled={busy}
          style={{
            padding: '7px 12px', fontSize: 12, fontWeight: 600,
            background: '#fff', color: '#991b1b',
            border: '1px solid #fecaca', borderRadius: 6,
            cursor: busy ? 'default' : 'pointer',
          }}
        >
          ✗ Disqualify
        </button>
        {canReject && onRejectResearch && (
          <button
            onClick={() => setRejecting(r => !r)}
            disabled={busy}
            title="The research isn't good enough. The prospect stays where they are and can be flagged again."
            style={{
              padding: '7px 12px', fontSize: 12, fontWeight: 600,
              background: '#fff', color: '#92400E',
              border: '1px solid #FCD34D', borderRadius: 6,
              cursor: busy ? 'default' : 'pointer',
            }}
          >
            ↺ Reject research
          </button>
        )}
        <div style={{ flex: 1 }} />
        <button
          onClick={approve}
          disabled={busy}
          title={
            needsAccount
              ? "Approve this prospect and their company's research (its signals publish)"
              : hasNote
              ? (override
                  ? 'Approve — your note will be used as the email hook'
                  : 'Approve — your note will be additional context for the AI')
              : 'Approve — the AI will pick a hook from LinkedIn capture + account data'
          }
          style={{
            padding: '7px 16px', fontSize: 13, fontWeight: 600,
            background: '#10b981',
            color: '#fff', border: 'none', borderRadius: 6,
            cursor: busy ? 'default' : 'pointer',
          }}
        >
          {busy ? 'Approving…' : needsAccount ? '✓ Approve both → next' : '✓ Approve → next'}
        </button>
      </div>

      {rejecting && (
        <div style={{ marginTop: 12, padding: 12, background: '#FFFBEB', border: '1px solid #FDE68A', borderRadius: 6 }}>
          <label style={{ display: 'block', fontSize: 12, fontWeight: 600, marginBottom: 4, color: '#92400E' }}>
            What was wrong with the research? (required — this is how we judge research quality)
          </label>
          <textarea
            value={rejectReason}
            onChange={e => setRejectReason(e.target.value)}
            rows={2}
            maxLength={1000}
            placeholder="e.g. Wrong company — they left Acme last year"
            style={{ width: '100%', fontSize: 13, padding: '6px 8px', border: '1px solid #d1d5db', borderRadius: 5, fontFamily: 'inherit', resize: 'vertical' }}
          />
          <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8, marginTop: 8 }}>
            <button
              onClick={() => { setRejecting(false); setRejectReason(''); }}
              disabled={busy}
              style={{ padding: '6px 12px', fontSize: 12, background: '#fff', border: '1px solid #d1d5db', borderRadius: 5, cursor: 'pointer' }}
            >
              Cancel
            </button>
            <button
              onClick={submitReject}
              disabled={busy || !rejectReason.trim()}
              style={{
                padding: '6px 12px', fontSize: 12, fontWeight: 600, border: 'none', borderRadius: 5,
                background: rejectReason.trim() ? '#B45309' : '#d1d5db', color: '#fff',
                cursor: rejectReason.trim() ? 'pointer' : 'default',
              }}
            >
              {busy ? 'Rejecting…' : 'Reject research'}
            </button>
          </div>
        </div>
      )}
    </div>
  );
}

function EmptyState({ campaignId, mode }) {
  return (
    <div style={{
      padding: 40, textAlign: 'center', color: '#6b7280',
      background: '#f9fafb', borderRadius: 10, border: '1px dashed #e5e7eb',
    }}>
      {mode === 'accounts' ? (
        <>
          <div style={{ fontSize: 32, marginBottom: 8 }}>✅</div>
          <div style={{ fontSize: 14, fontWeight: 600, color: '#1A3A5C' }}>No company research waiting</div>
          <div style={{ fontSize: 12, marginTop: 4 }}>
            Company research that Claude saves through the GoWarm connector appears here for sign-off.
          </div>
        </>
      ) : mode === 'review' ? (
        <>
          <div style={{ fontSize: 32, marginBottom: 8 }}>✅</div>
          <div style={{ fontSize: 14, fontWeight: 600, color: '#1A3A5C' }}>Nothing waiting for review</div>
          <div style={{ fontSize: 12, marginTop: 4 }}>
            Flag prospects for research from the prospect list or panel. Results appear here once
            background research finishes (usually within a few minutes).
          </div>
        </>
      ) : campaignId ? (
        <>
          <div style={{ fontSize: 32, marginBottom: 8 }}>🎉</div>
          <div style={{ fontSize: 14, fontWeight: 600, color: '#1A3A5C' }}>Queue clear</div>
          <div style={{ fontSize: 12, marginTop: 4 }}>
            All target-stage prospects in this campaign have been researched.
          </div>
        </>
      ) : (
        <div style={{ fontSize: 13 }}>Pick a campaign to start researching.</div>
      )}
    </div>
  );
}
