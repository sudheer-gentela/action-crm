// DraftCard.js — extracted from ProspectingView.js (2026 module split).
// Verbatim component bodies; only imports added. No behavior changes.

import React, { useState, useEffect, useCallback, useRef } from 'react';
import LinkedInDataDrawer from '../LinkedInDataDrawer';
import PersonalizeProvenanceFooter from '../PersonalizeProvenanceFooter';
import SourceChips from '../SourceChips';

// ── AI rationale block ────────────────────────────────────────────────────────
// Renders the skill's rep-facing reasoning (why this hook / angle) and any
// confidence notes (caveats: shaky ICP fit, sparse data, missing prior touch).
// These are the decision inputs for "AI draft vs sequence default vs edit" —
// the dispatcher now preserves them on personalize_sources (rationale /
// confidenceNotes). Renders nothing when both are absent (older drafts).
function AiRationaleBlock({ sources }) {
  const rationale  = sources?.rationale || null;
  const confidence = sources?.confidenceNotes || null;
  if (!rationale && !confidence) return null;
  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginTop: 6 }}>
      {rationale && (
        <div style={{ padding: '8px 10px', background: '#f5f3ff', border: '1px solid #ddd6fe', borderRadius: 6, fontSize: 12, color: '#5b21b6', lineHeight: 1.5 }}>
          <span style={{ fontWeight: 700 }}>🧠 Why this draft:</span> {rationale}
        </div>
      )}
      {confidence && (
        <div style={{ padding: '8px 10px', background: '#fffbeb', border: '1px solid #fde68a', borderRadius: 6, fontSize: 12, color: '#92400e', lineHeight: 1.5 }}>
          <span style={{ fontWeight: 700 }}>⚠️ AI caveats:</span> {confidence}
        </div>
      )}
    </div>
  );
}

// ── Claude provenance ─────────────────────────────────────────────────────────
// Drafts Claude saved through the GoWarm MCP tools (2026_148). The firer
// snapshots the research sources onto personalize_sources with
// engine 'claude_mcp', so the rep can check what the note rests on before
// sending. Renders nothing for GoWarm's own drafts.
function ClaudeSourcesBlock({ sources }) {
  if (sources?.engine !== 'claude_mcp') return null;
  const list = Array.isArray(sources.researchSources) ? sources.researchSources : [];
  return (
    <div style={{ marginTop: 6, padding: '8px 10px', background: '#eef2ff', border: '1px solid #c7d2fe', borderRadius: 6 }}>
      <div style={{ fontSize: 12, color: '#3730a3', fontWeight: 700 }}>
        ✍️ Written by Claude{sources.savedAt ? ` · ${new Date(sources.savedAt).toLocaleDateString()}` : ''}
      </div>
      {list.length > 0
        ? <SourceChips sources={list} label="Based on" />
        : <div style={{ fontSize: 11, color: '#6b7280', marginTop: 4 }}>No sources were saved with this draft.</div>}
    </div>
  );
}

function DraftCard({ draft, subject, body, isOpen, sending, sendError, onToggle, onSubjectChange, onBodyChange, onSend, onApprove, approving, onComplete, onDiscard, onConvertAndSend, onUndoEnrollment, compact = false, onDrawerToggle }) {
  const overdue  = draft.isOverdue || (draft.scheduledSendAt && new Date(draft.scheduledSendAt) < new Date());
  const channel  = draft.channel || 'email';
  const isEmail  = channel === 'email';

  // ── Personalize drawer state ────────────────────────────────────────────────
  // Local to the card; bubble up via onDrawerToggle so the parent panel can
  // widen to accommodate the drawer. Only relevant when the card is itself
  // expanded (isOpen) — collapsing the card auto-closes the drawer.
  const [drawerOpen, setDrawerOpen] = useState(false);
  const [copied, setCopied] = useState(false);
  const bodyRef = useRef(null);

  const linkedinUrl = draft.prospect?.linkedinUrl || draft.prospect?.linkedin_url || null;

  useEffect(() => {
    // Close drawer + tell parent when the card collapses.
    if (!isOpen && drawerOpen) {
      setDrawerOpen(false);
      if (onDrawerToggle) onDrawerToggle(false);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [isOpen]);

  const toggleDrawer = useCallback(() => {
    setDrawerOpen(prev => {
      const next = !prev;
      if (onDrawerToggle) onDrawerToggle(next);
      return next;
    });
  }, [onDrawerToggle]);

  const closeDrawer = useCallback(() => {
    setDrawerOpen(false);
    if (onDrawerToggle) onDrawerToggle(false);
  }, [onDrawerToggle]);

  // Insert snippet at cursor position in the body textarea, or append if not
  // focused. Always inserts on its own line (or pair of lines) for readability.
  const handleInsertSnippet = useCallback((snippet) => {
    if (!snippet) return;
    const ta = bodyRef.current;
    const cur = body || '';
    const text = snippet.trim();
    if (!ta || ta !== document.activeElement) {
      // No focus → append with a blank line separator.
      const sep = cur && !cur.endsWith('\n\n') ? (cur.endsWith('\n') ? '\n' : '\n\n') : '';
      onBodyChange(cur + sep + text);
      return;
    }
    const start = ta.selectionStart ?? cur.length;
    const end   = ta.selectionEnd   ?? cur.length;
    const before = cur.slice(0, start);
    const after  = cur.slice(end);
    // Add blank-line buffers if the surrounding text isn't already broken.
    const lead  = before && !before.endsWith('\n\n') ? (before.endsWith('\n') ? '\n' : '\n\n') : '';
    const trail = after && !after.startsWith('\n')   ? '\n' : '';
    const inserted = lead + text + trail;
    const next = before + inserted + after;
    onBodyChange(next);
    // Restore cursor after the inserted block on next tick.
    setTimeout(() => {
      if (bodyRef.current) {
        const pos = (before + inserted).length;
        bodyRef.current.focus();
        bodyRef.current.setSelectionRange(pos, pos);
      }
    }, 0);
  }, [body, onBodyChange]);

  const drawerVisible = drawerOpen && isOpen;

  const scheduledLabel = draft.scheduledSendAt
    ? new Date(draft.scheduledSendAt).toLocaleDateString(undefined, { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' })
    : null;

  const CHANNEL_LABEL = { email: '✉️ Email', linkedin: '🔗 LinkedIn', call: '📞 Call', task: '📋 Task' };
  const channelLabel  = CHANNEL_LABEL[channel] || channel;

  // Slice 3: intent badge — surfaces the step_intent the dispatcher used to
  // pick the skill template (first_touch, follow_up, breakup,
  // connection_request, post_accept_message, nurture_dm). Sourced from
  // draft.personalizeSources.stepIntent. Shows the inference source as a
  // secondary marker (Auto vs Override) so the rep can see when a sequence
  // author forced something specific.
  const INTENT_LABEL = {
    first_touch:           'First touch',
    follow_up:             'Follow-up',
    breakup:               'Breakup',
    connection_request:    'Connection req',
    post_accept_message:   'Post-accept DM',
    nurture_dm:            'Nurture DM',
  };
  const INTENT_COLOR = {
    first_touch:           { bg: '#dcfce7', fg: '#166534' },
    follow_up:             { bg: '#dbeafe', fg: '#1e40af' },
    breakup:               { bg: '#fee2e2', fg: '#991b1b' },
    connection_request:    { bg: '#e0e7ff', fg: '#3730a3' },
    post_accept_message:   { bg: '#fef3c7', fg: '#92400e' },
    nurture_dm:            { bg: '#f3e8ff', fg: '#6b21a8' },
  };
  const stepIntent    = draft.personalizeSources?.stepIntent || null;
  const intentSource  = draft.personalizeSources?.intentSource || null;
  const intentLabel   = stepIntent ? INTENT_LABEL[stepIntent] : null;
  const intentColor   = stepIntent ? INTENT_COLOR[stepIntent] : null;

  // ── Sequence default (revert) ───────────────────────────────────────────────
  // GET /drafts now returns `sequenceDefault` — the rendered step template,
  // i.e. exactly what the firer would send with no personalisation. The button
  // swaps the editor content to it; persistence rides the existing save flow
  // (parents PATCH subject/body before send/approve), so no new endpoint.
  const seqDefault = draft.sequenceDefault || null;
  const matchesDefault = !!seqDefault
    && (subject || '') === (seqDefault.subject || '')
    && (body || '')    === (seqDefault.body || '');
  const handleUseDefault = useCallback(() => {
    if (!seqDefault) return;
    onSubjectChange(seqDefault.subject || '');
    onBodyChange(seqDefault.body || '');
  }, [seqDefault, onSubjectChange, onBodyChange]);

  return (
    <div style={{
      border: `1.5px solid ${overdue ? '#fecaca' : '#e5e7eb'}`,
      borderRadius: 10, background: '#fff', overflow: 'hidden',
    }}>
      {/* Header row */}
      <div
        onClick={onToggle}
        style={{
          display: 'flex', alignItems: 'center', gap: 10,
          padding: '10px 14px', cursor: 'pointer',
          background: overdue ? '#fef2f2' : '#f9fafb',
        }}
      >
        <span style={{ fontSize: 14 }}>{isEmail ? '✉️' : channel === 'linkedin' ? '🔗' : channel === 'call' ? '📞' : '📋'}</span>

        {!compact && (
          <div style={{ fontSize: 12, fontWeight: 600, color: '#374151', flexShrink: 0 }}>
            {draft.prospect?.firstName} {draft.prospect?.lastName}
            {draft.prospect?.companyName && (
              <span style={{ fontWeight: 400, color: '#9ca3af' }}> · {draft.prospect.companyName}</span>
            )}
          </div>
        )}

        <div style={{
          fontSize: 11, color: '#6b7280',
          padding: '2px 8px', borderRadius: 10,
          background: '#eff6ff', border: '1px solid #bfdbfe',
          flexShrink: 0,
        }}>
          {draft.sequenceName} · step {draft.stepOrder}
        </div>

        {intentLabel && intentColor && (
          <span
            title={intentSource === 'override'
              ? `Intent set explicitly on this step (skill template: ${stepIntent})`
              : `Intent inferred from step position + engagement history (skill template: ${stepIntent})`}
            style={{
              fontSize: 10, fontWeight: 600,
              padding: '2px 8px', borderRadius: 10,
              background: intentColor.bg, color: intentColor.fg,
              border: `1px solid ${intentColor.fg}33`,
              flexShrink: 0,
              display: 'inline-flex', alignItems: 'center', gap: 4,
            }}
          >
            {intentLabel}
            {intentSource === 'override' && (
              <span style={{ fontSize: 9, opacity: 0.7 }}>●</span>
            )}
          </span>
        )}

        <div style={{
          flex: 1, fontSize: 12, color: '#374151',
          overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap',
        }}>
          {isEmail ? (subject || '(no subject)') : channelLabel}
        </div>

        {overdue ? (
          <span style={{
            fontSize: 10, fontWeight: 700, padding: '2px 8px',
            borderRadius: 10, background: '#fee2e2', color: '#dc2626', flexShrink: 0,
          }}>
            OVERDUE
          </span>
        ) : scheduledLabel && (
          <span style={{ fontSize: 11, color: '#9ca3af', flexShrink: 0 }}>{scheduledLabel}</span>
        )}

        <span style={{ fontSize: 11, color: '#9ca3af' }}>{isOpen ? '▲' : '▼'}</span>
      </div>

      {/* Expanded content + actions */}
      {isOpen && (
        <div style={{ padding: 14, borderTop: '1px solid #f3f4f6', display: 'flex', flexDirection: 'column', gap: 10 }}>

          {/* ── EMAIL channel ─────────────────────────────────────────── */}
          {isEmail && (
            <div style={{ display: 'flex', gap: 12, alignItems: 'stretch' }}>
              {/* Editor column min-width:
                 - In panel context (compact), parent .pv-detail-panel widens via
                   .pv-detail-panel--with-drawer (520→920px) when the drawer opens,
                   so we let this column squeeze (minWidth:0) — the panel handles width.
                 - In all-prospects context (!compact), there's no parent panel to widen
                   (the card sits in a flat tab body). Without a minimum the editor would
                   squeeze unreadably narrow next to the 360px drawer. 360px keeps the
                   subject/body inputs usable on typical desktop widths. */}
              <div style={{ flex: 1, minWidth: compact ? 0 : 360, display: 'flex', flexDirection: 'column', gap: 10 }}>
              {draft.channelDrift && draft.draftChannel === 'linkedin' && (
                <div style={{ padding: '10px 12px', background: '#fffbeb', borderRadius: 8, border: '1px solid #fcd34d', fontSize: 12, color: '#92400e' }}>
                  ⚡ This step was changed from <strong>LinkedIn</strong> to <strong>Email</strong> after the draft was created. The body below was written for LinkedIn — review and edit before sending.
                </div>
              )}
              {draft.suggestedSender && (
                <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8 }}>
                  {/* "Likely": the real mailbox is chosen by rotation at the moment
                      of sending (campaign selection, daily limits, gap between
                      sends), so this is the current best guess, not a promise. */}
                  <div
                    style={{ fontSize: 11, color: '#6b7280' }}
                    title="The mailbox is picked when the email sends, based on the campaign's sender selection, each mailbox's daily limit and the gap between sends. This is the most likely one right now."
                  >
                    Likely from:{' '}
                    <span style={{
                      fontWeight: 600, color: '#374151',
                      background: '#f3f4f6', padding: '2px 8px', borderRadius: 5,
                    }}>
                      {draft.suggestedSender.provider === 'gmail' ? '📧' : '📮'} {draft.suggestedSender.email}
                      {draft.suggestedSender.label && ` (${draft.suggestedSender.label})`}
                    </span>
                  </div>
                  {linkedinUrl && (
                    <button
                      type="button"
                      onClick={toggleDrawer}
                      style={{
                        fontSize: 11, padding: '4px 10px', borderRadius: 5,
                        border: `1px solid ${drawerOpen ? '#0077B5' : '#d1d5db'}`,
                        background: drawerOpen ? '#0077B5' : '#fff',
                        color: drawerOpen ? '#fff' : '#374151',
                        cursor: 'pointer', fontWeight: 500, flexShrink: 0,
                      }}
                    >
                      ✨ Personalize
                    </button>
                  )}
                </div>
              )}
              {!draft.suggestedSender && linkedinUrl && (
                <div style={{ display: 'flex', justifyContent: 'flex-end' }}>
                  <button
                    type="button"
                    onClick={toggleDrawer}
                    style={{
                      fontSize: 11, padding: '4px 10px', borderRadius: 5,
                      border: `1px solid ${drawerOpen ? '#0077B5' : '#d1d5db'}`,
                      background: drawerOpen ? '#0077B5' : '#fff',
                      color: drawerOpen ? '#fff' : '#374151',
                      cursor: 'pointer', fontWeight: 500,
                    }}
                  >
                    ✨ Personalize
                  </button>
                </div>
              )}
              <div>
                <label style={{ display: 'block', fontSize: 11, fontWeight: 600, color: '#6b7280', marginBottom: 4, textTransform: 'uppercase', letterSpacing: 0.3 }}>
                  Subject{!subject && <span style={{ color: '#dc2626' }}> *required</span>}
                </label>
                <input
                  value={subject}
                  onChange={e => onSubjectChange(e.target.value)}
                  placeholder={!subject ? 'Enter email subject…' : ''}
                  style={{ width: '100%', padding: '8px 11px', borderRadius: 7, border: `1px solid ${!subject ? '#fca5a5' : '#e5e7eb'}`, fontSize: 13, boxSizing: 'border-box', fontFamily: 'inherit', color: '#111' }}
                />
              </div>
              <div>
                <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: 4 }}>
                  <label style={{ fontSize: 11, fontWeight: 600, color: '#6b7280', textTransform: 'uppercase', letterSpacing: 0.3 }}>
                    Body
                  </label>
                  {seqDefault && !matchesDefault && (
                    <button
                      type="button"
                      onClick={handleUseDefault}
                      title="Replace the AI draft with the sequence step's own template, rendered for this prospect. You can still edit before sending."
                      style={{
                        fontSize: 11, padding: '2px 10px', borderRadius: 5,
                        border: '1px solid #d1d5db', background: '#fff', color: '#374151',
                        cursor: 'pointer', fontWeight: 500,
                      }}
                    >
                      ↩ Use sequence default
                    </button>
                  )}
                  {seqDefault && matchesDefault && (
                    <span style={{ fontSize: 10, color: '#9ca3af', fontStyle: 'italic' }}>
                      Showing sequence default
                    </span>
                  )}
                </div>
                <textarea
                  ref={bodyRef}
                  value={body}
                  onChange={e => onBodyChange(e.target.value)}
                  rows={8}
                  style={{ width: '100%', padding: '8px 11px', borderRadius: 7, border: '1px solid #e5e7eb', fontSize: 13, boxSizing: 'border-box', fontFamily: 'inherit', color: '#111', resize: 'vertical', lineHeight: 1.6 }}
                />
                {/* Email drafts no longer carry a signature: the mailbox is picked by
                    rotation only at send time, and that mailbox's signature is
                    appended then. Without this line reps would see an unsigned
                    body and paste their own signature in. */}
                <div style={{ marginTop: 4, fontSize: 11, color: '#9ca3af' }}>
                  Your signature is added automatically when this email sends, from whichever mailbox sends it (unless this step is set to no signature).
                </div>
                {/* Phase 3: AI provenance — what LinkedIn data the AI saw when drafting */}
                {draft.personalizeSources && (
                  <PersonalizeProvenanceFooter sources={draft.personalizeSources} />
                )}
                {/* Skill rationale + caveats — the rep's decision inputs */}
                <AiRationaleBlock sources={draft.personalizeSources} />
                <ClaudeSourcesBlock sources={draft.personalizeSources} />
              </div>
              </div>
              {drawerVisible && (
                <LinkedInDataDrawer
                  linkedinUrl={linkedinUrl}
                  onInsert={handleInsertSnippet}
                  onClose={closeDrawer}
                />
              )}
            </div>
          )}

          {/* ── LINKEDIN channel ──────────────────────────────────────── */}
          {channel === 'linkedin' && (
            <>
              {draft.channelDrift && draft.draftChannel === 'email' && (
                <div style={{ padding: '10px 12px', background: '#fffbeb', borderRadius: 8, border: '1px solid #fcd34d', fontSize: 12, color: '#92400e' }}>
                  ⚡ This step was changed from <strong>Email</strong> to <strong>LinkedIn</strong> after the draft was created. The message below was written as an email — trim it before posting to LinkedIn.
                </div>
              )}
              <div style={{ padding: '10px 12px', background: '#f0f9ff', borderRadius: 8, border: '1px solid #bae6fd' }}>
                <div style={{
                  display: 'flex', alignItems: 'center', justifyContent: 'space-between',
                  marginBottom: 6,
                }}>
                  <div style={{ fontSize: 11, fontWeight: 700, color: '#0369a1', textTransform: 'uppercase', letterSpacing: '0.05em' }}>
                    🔗 LinkedIn Message
                  </div>
                  {body && (
                    <button
                      type="button"
                      onClick={async () => {
                        try {
                          if (navigator.clipboard?.writeText) {
                            await navigator.clipboard.writeText(body);
                          } else {
                            // Fallback for non-secure contexts / older browsers.
                            const ta = document.createElement('textarea');
                            ta.value = body;
                            ta.style.position = 'fixed';
                            ta.style.opacity = '0';
                            document.body.appendChild(ta);
                            ta.select();
                            document.execCommand('copy');
                            document.body.removeChild(ta);
                          }
                          setCopied(true);
                          setTimeout(() => setCopied(false), 2000);
                        } catch (e) {
                          // Leave the label unchanged if copy genuinely failed.
                        }
                      }}
                      style={{
                        padding: '3px 10px', borderRadius: 6,
                        border: `1px solid ${copied ? '#86efac' : '#bae6fd'}`,
                        background: copied ? '#f0fdf4' : '#fff',
                        color: copied ? '#15803d' : '#0369a1',
                        fontSize: 11, fontWeight: 600, cursor: 'pointer',
                        transition: 'all 0.15s ease',
                      }}
                    >
                      {copied ? '✓ Copied' : '📋 Copy message'}
                    </button>
                  )}
                </div>
                {body ? (
                  <div style={{ fontSize: 13, color: '#374151', lineHeight: 1.6, whiteSpace: 'pre-wrap' }}>{body}</div>
                ) : (
                  <div style={{ fontSize: 12, color: '#94a3b8', fontStyle: 'italic' }}>No message template — send a personalised note.</div>
                )}
              </div>
              {/* Phase 3: AI provenance — same component as email channel for consistency */}
              {draft.personalizeSources && (
                <PersonalizeProvenanceFooter sources={draft.personalizeSources} />
              )}
              {/* Skill rationale + caveats — same decision inputs as email */}
              <AiRationaleBlock sources={draft.personalizeSources} />
              <ClaudeSourcesBlock sources={draft.personalizeSources} />
              {draft.prospect?.linkedinUrl || draft.prospect?.linkedin_url ? (
                <a
                  href={draft.prospect.linkedinUrl || draft.prospect.linkedin_url}
                  target="_blank"
                  rel="noreferrer"
                  style={{ display: 'inline-flex', alignItems: 'center', gap: 6, padding: '7px 14px', borderRadius: 7, fontSize: 12, fontWeight: 600, background: '#0a66c2', color: '#fff', textDecoration: 'none', alignSelf: 'flex-start' }}
                >
                  🔗 Open LinkedIn Profile ↗
                </a>
              ) : (
                <div style={{ fontSize: 12, color: '#94a3b8', fontStyle: 'italic' }}>
                  No LinkedIn URL on this prospect — add it in their profile.
                </div>
              )}
              <div style={{ fontSize: 11, color: '#6b7280', background: '#f8fafc', borderRadius: 6, padding: '8px 10px' }}>
                💡 Copy the message, open the profile, send it on LinkedIn, then click <strong>Mark as Done</strong> to advance the sequence.
              </div>
            </>
          )}

          {/* ── CALL / TASK channel ───────────────────────────────────── */}
          {(channel === 'call' || channel === 'task') && (
            <>
              <div style={{ padding: '10px 12px', background: '#f9fafb', borderRadius: 8, border: '1px solid #e5e7eb' }}>
                <div style={{ fontSize: 11, fontWeight: 700, color: '#6b7280', marginBottom: 6, textTransform: 'uppercase', letterSpacing: '0.05em' }}>
                  {channel === 'call' ? '📞 Call Note' : '📋 Task Note'}
                </div>
                {draft.taskNote || body ? (
                  <div style={{ fontSize: 13, color: '#374151', lineHeight: 1.6, whiteSpace: 'pre-wrap' }}>
                    {draft.taskNote || body}
                  </div>
                ) : (
                  <div style={{ fontSize: 12, color: '#94a3b8', fontStyle: 'italic' }}>No note for this step.</div>
                )}
              </div>
              <div style={{ fontSize: 11, color: '#6b7280', background: '#f8fafc', borderRadius: 6, padding: '8px 10px' }}>
                💡 {channel === 'call' ? 'Make the call' : 'Complete the task'}, then click <strong>Mark as Done</strong> to advance the sequence.
              </div>
            </>
          )}

          {sendError && (
            <div style={{ padding: '8px 12px', background: '#fef2f2', border: '1px solid #fecaca', borderRadius: 6, fontSize: 12, color: '#dc2626' }}>
              ⚠️ {sendError}
            </div>
          )}

          {/* Actions */}
          <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end', alignItems: 'center' }}>
            {/* Slice 4: Undo enrollment — stops the whole enrollment and
                discards all unsent drafts, not just this one. Distinct from
                Discard (which just removes this single step). */}
            {onUndoEnrollment && (
              <button
                onClick={onUndoEnrollment}
                title="Stop the entire enrollment and discard all unsent drafts. Sent touches cannot be recalled."
                style={{
                  padding: '7px 12px', borderRadius: 7,
                  border: '1px solid #d1d5db', background: '#fff', color: '#6b7280',
                  fontSize: 11, fontWeight: 500, cursor: 'pointer',
                  marginRight: 'auto',
                }}
              >
                ↩ Undo enrollment
              </button>
            )}
            <button
              onClick={onDiscard}
              style={{ padding: '7px 14px', borderRadius: 7, border: '1px solid #fecaca', background: '#fef2f2', color: '#dc2626', fontSize: 12, fontWeight: 600, cursor: 'pointer' }}
            >
              🗑 Discard
            </button>
            {isEmail ? (
              <>
                {onApprove && (
                  <button
                    onClick={onApprove}
                    disabled={sending || approving || !subject}
                    title={!subject ? 'Enter a subject line first'
                                    : 'Queue for paced sending — respects your per-account delay, daily limit, and send window'}
                    style={{
                      padding: '7px 14px', borderRadius: 7,
                      border: '1px solid #6ee7b7',
                      background: (sending || approving || !subject) ? '#f3f4f6' : '#ecfdf5',
                      color: (sending || approving || !subject) ? '#9ca3af' : '#047857',
                      fontSize: 12, fontWeight: 600,
                      cursor: (sending || approving || !subject) ? 'not-allowed' : 'pointer',
                    }}
                  >
                    {approving ? '⏳ Queuing…' : '✅ Approve & queue'}
                  </button>
                )}
                <button
                  onClick={onSend}
                  disabled={sending || approving || !subject}
                  title={!subject ? 'Enter a subject line first' : 'Send immediately, bypassing the queue delay'}
                  style={{
                    padding: '7px 18px', borderRadius: 7, border: 'none',
                    background: (sending || approving || !subject) ? '#9ca3af' : '#0F9D8E', color: '#fff',
                    fontSize: 12, fontWeight: 600, cursor: (sending || approving || !subject) ? 'not-allowed' : 'pointer',
                  }}
                >
                  {sending ? '⏳ Sending…' : '📤 Send Now'}
                </button>
              </>
            ) : (
              <button
                onClick={onComplete}
                disabled={sending}
                style={{
                  padding: '7px 18px', borderRadius: 7, border: 'none',
                  background: sending ? '#9ca3af' : (channel === 'call' ? '#9a3412' : '#0F9D8E'), color: '#fff',
                  fontSize: 12, fontWeight: 600, cursor: sending ? 'not-allowed' : 'pointer',
                }}
              >
                {sending
                  ? '⏳ Saving…'
                  : channel === 'call'
                    ? '📞 Log call & complete'
                    : '✅ Mark as Done'}
              </button>
            )}
          </div>
        </div>
      )}
    </div>
  );
}


export default DraftCard;
