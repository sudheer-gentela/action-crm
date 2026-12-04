const express = require('express');
const router = express.Router();
const authenticateToken = require('../middleware/auth.middleware');
const { orgContext } = require('../middleware/orgContext.middleware');
const requireModule = require('../middleware/requireModule.middleware');
const AccountProspectingService = require('../services/accountProspecting.service');
// Agent research (2026_148): Claude's account research, reviewed by a person.
const ResearchPipeline = require('../services/research/ResearchPipelineService');
const AgentResearchService = require('../services/agentResearch/AgentResearchService');

// Same error shape as the prospect research routes.
function sendResearchError(res, err, fallback, label) {
  if (err && [400, 404, 409].includes(err.statusCode)) {
    return res.status(err.statusCode).json({ error: {
      message: err.message, code: err.code, ...(err.details ? { details: err.details } : {}),
    } });
  }
  console.error(label, err);
  return res.status(500).json({ error: { message: fallback } });
}

router.use(authenticateToken);
router.use(orgContext);
router.use(requireModule('prospecting'));

// ── GET /api/accounts/:id/prospecting ────────────────────────────────────────
// Returns the full prospecting picture for an account
router.get('/:id/prospecting', async (req, res) => {
  try {
    const overview = await AccountProspectingService.getAccountOverview(
      parseInt(req.params.id), req.orgId
    );

    if (!overview) {
      return res.status(404).json({ error: { message: 'Account not found' } });
    }

    res.json(overview);
  } catch (error) {
    console.error('Account prospecting overview error:', error);
    res.status(500).json({ error: { message: 'Failed to fetch account prospecting overview' } });
  }
});

// ── GET /api/accounts/:id/coverage ───────────────────────────────────────────
// Returns coverage scorecard for an account against a playbook
router.get('/:id/coverage', async (req, res) => {
  try {
    const { playbookId } = req.query;

    if (!playbookId) {
      return res.status(400).json({ error: { message: 'playbookId query parameter is required' } });
    }

    const scorecard = await AccountProspectingService.getCoverageScorecard(
      parseInt(req.params.id), req.orgId, parseInt(playbookId)
    );

    if (!scorecard) {
      return res.status(404).json({ error: { message: 'Playbook not found' } });
    }

    res.json(scorecard);
  } catch (error) {
    console.error('Coverage scorecard error:', error);
    res.status(500).json({ error: { message: 'Failed to generate coverage scorecard' } });
  }
});

// ═════════════════════════════════════════════════════════════════════════
// Agent research (2026_148). Paths are chosen so the plain accounts router,
// mounted first on /api/accounts, never matches them (it has no GET /:id).
// Approve/reject: any org member with the Prospecting module — the same rule
// as approving a prospect's research today.
// ═════════════════════════════════════════════════════════════════════════

// ── GET /api/accounts/research-review — account research waiting on a person
// ?scope=mine|all (mine = research Claude saved acting as you) &limit= &offset=
router.get('/research-review', async (req, res) => {
  try {
    const out = await ResearchPipeline.listAccountResearchForReview({
      orgId: req.orgId, userId: req.user.userId,
      scope: req.query.scope === 'all' ? 'all' : 'mine',
      limit: req.query.limit, offset: req.query.offset,
    });
    res.json(out);
  } catch (err) {
    sendResearchError(res, err, 'Failed to load account research', 'GET /accounts/research-review error:');
  }
});

// ── POST /api/accounts/research/bulk-approve — Body: { researchIds: number[] }
router.post('/research/bulk-approve', async (req, res) => {
  try {
    res.json(await ResearchPipeline.approveAccountResearchBulk({
      orgId: req.orgId, userId: req.user.userId, researchIds: req.body?.researchIds,
    }));
  } catch (err) {
    sendResearchError(res, err, 'Failed to approve account research', 'POST /accounts/research/bulk-approve error:');
  }
});

// ── POST /api/accounts/research/bulk-reject — Body: { researchIds, reason }
router.post('/research/bulk-reject', async (req, res) => {
  try {
    res.json(await ResearchPipeline.rejectAccountResearchBulk({
      orgId: req.orgId, userId: req.user.userId,
      researchIds: req.body?.researchIds, reason: req.body?.reason,
    }));
  } catch (err) {
    sendResearchError(res, err, 'Failed to reject account research', 'POST /accounts/research/bulk-reject error:');
  }
});

// ── POST /api/accounts/research/:researchId/approve ──────────────────────────
// Publishes the held signals and copies the brief to the account.
router.post('/research/:researchId/approve', async (req, res) => {
  try {
    res.json(await ResearchPipeline.approveAccountResearch({
      orgId: req.orgId, userId: req.user.userId, researchId: parseInt(req.params.researchId, 10),
    }));
  } catch (err) {
    sendResearchError(res, err, 'Failed to approve account research', 'POST /accounts/research/:researchId/approve error:');
  }
});

// ── POST /api/accounts/research/:researchId/reject — Body: { reason } ────────
router.post('/research/:researchId/reject', async (req, res) => {
  try {
    res.json(await ResearchPipeline.rejectAccountResearch({
      orgId: req.orgId, userId: req.user.userId,
      researchId: parseInt(req.params.researchId, 10), reason: req.body?.reason,
    }));
  } catch (err) {
    sendResearchError(res, err, 'Failed to reject account research', 'POST /accounts/research/:researchId/reject error:');
  }
});

// ── GET /api/accounts/:id/research — the account research panel ─────────────
// Same picture Claude gets from get_account_context: approved and waiting
// research with sources and signals, published signals, prospects (any
// owner), contacts and deals.
router.get('/:id/research', async (req, res) => {
  try {
    const accountId = parseInt(req.params.id, 10);
    if (!Number.isInteger(accountId) || accountId <= 0) {
      return res.status(400).json({ error: { message: 'Invalid account id' } });
    }
    const out = await AgentResearchService.getAccountContext({
      actor: { userId: req.user.userId, orgId: req.orgId }, accountId,
    });
    if (!out.ok) return res.status(400).json({ error: { message: out.message } });
    if (!out.found) return res.status(404).json({ error: { message: 'Account not found' } });
    delete out.ok;
    res.json(out);
  } catch (err) {
    sendResearchError(res, err, 'Failed to load account research', 'GET /accounts/:id/research error:');
  }
});

module.exports = router;
