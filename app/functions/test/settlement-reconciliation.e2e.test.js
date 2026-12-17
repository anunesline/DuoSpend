'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');

const projectId = process.env.GCLOUD_PROJECT || 'demo-orbit-security';
if (!admin.apps.length) admin.initializeApp({projectId});
const db = admin.firestore();
const auth = admin.auth();
const authBase = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const callableUrl = `http://127.0.0.1:5001/${projectId}/us-central1/reconcileSettlementAmendment`;
let sequence = 0;

async function createUser() {
  sequence += 1;
  const email = `reconcile-${Date.now()}-${sequence}@example.test`;
  const password = 'OrbitTest123!';
  const created = await auth.createUser({email, password, emailVerified: true});
  const response = await fetch(`${authBase}/accounts:signInWithPassword?key=demo`, {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  const body = await response.json();
  assert.equal(response.ok, true, JSON.stringify(body));
  return {uid: created.uid, idToken: body.idToken};
}

async function call(user, reconciliationId) {
  const response = await fetch(callableUrl, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${user.idToken}`},
    body: JSON.stringify({data: {reconciliationId}}),
  });
  return {http: response.status, body: await response.json()};
}

async function seed({amountCents = 10000, revision = 1, existing = [], operation = true} = {}) {
  const user = await createUser();
  const walletId = `shared-${user.uid}`;
  const transactionId = `transaction-${user.uid}`;
  const reconciliationId = `${walletId}:${transactionId}:${revision}`;
  const wallet = db.doc(`wallets/${walletId}`);
  await wallet.set({ownerId: user.uid, type: 'shared', memberIds: [user.uid, 'debtor'], balance: 0});
  await wallet.collection('transactions').doc(transactionId).set({
    id: transactionId, walletId, type: 'expense', value: amountCents / 100,
    paidByMemberId: user.uid, memberShares: amountCents ? {debtor: amountCents / 100} : {},
    financialStatus: 'settled', financialRevision: revision,
  });
  const sourceOperationId = `${transactionId}:financial-amendment:${revision}`;
  if (operation) await db.doc(`financialOperations/${sourceOperationId}`).set({operationId: sourceOperationId, reason: 'Ajuste aprovado', state: 'applied'});
  await db.doc(`settlementReconciliations/${reconciliationId}`).set({
    walletId, transactionId, financialRevision: revision, sourceRevision: `${transactionId}:${revision}`,
    operationId: sourceOperationId, status: 'pending', createdAt: new Date().toISOString(),
  });
  for (const settlement of existing) {
    await wallet.collection('settlements').doc(settlement.id).set({walletId, ...settlement});
  }
  return {user, wallet, walletId, transactionId, reconciliationId, sourceOperationId};
}

test('active reset leaves reconciliation pending and allows one replayable projection afterwards', async () => {
  const {user, wallet, reconciliationId} = await seed();
  const marker = db.doc(`personalFinancialResets/${user.uid}`);
  const reconciliation = db.doc(`settlementReconciliations/${reconciliationId}`);
  const operation = db.doc(`financialOperations/${reconciliationId}:settlement-reconciliation`);
  const before = (await reconciliation.get()).data();
  await marker.set({status: 'running'});
  const blocked = await call(user, reconciliationId);
  assert.equal(blocked.body.error?.message, 'personal_financial_reset_in_progress');
  assert.deepEqual((await reconciliation.get()).data(), before);
  assert.equal((await wallet.collection('settlements').get()).size, 0);
  assert.equal((await operation.get()).exists, false);
  await marker.update({status: 'completed'});
  assert.equal((await call(user, reconciliationId)).body.result?.reconciliation.status, 'applied');
  assert.equal((await call(user, reconciliationId)).body.result?.idempotent, true);
  assert.equal((await wallet.collection('settlements').get()).size, 1);
});

test('reset ordering with reconciliation preserves one projection and leaves pending on rejection', async () => {
  const {exerciseFinancialResetOrder} = require('./reset-race-fixture');
  for (const order of ['finance-first', 'reset-first', 'simultaneous']) {
    const {user, wallet, reconciliationId, sourceOperationId} = await seed();
    const source = db.doc(`financialOperations/${sourceOperationId}`);
    const history = (await source.get()).data();
    await exerciseFinancialResetOrder({db, user, order, operation: 'reconcile',
      perform: () => call(user, reconciliationId),
      verify: async applied => {
        const reconciliation = (await db.doc(`settlementReconciliations/${reconciliationId}`).get()).data();
        assert.equal(reconciliation.status, applied ? 'applied' : 'pending');
        assert.equal((await wallet.collection('settlements').get()).size, applied ? 1 : 0);
        assert.equal((await db.doc(`financialOperations/${reconciliationId}:settlement-reconciliation`).get()).exists, applied);
        assert.equal((await wallet.get()).data().balance, 0);
        assert.deepEqual((await source.get()).data(), history);
      }});
  }
});

test('supersedes pending and awaiting confirmations for greater, lower, and zero differences without deleting history', async () => {
  for (const [amountCents, priorAmount, status, expected] of [[12500, 100, 'pending', 12500], [7500, 100, 'awaiting_confirmation', 7500], [0, 100, 'pending', 0]]) {
    const fixture = await seed({amountCents, existing: [{id: 'old', fromMemberId: 'debtor', toMemberId: fixtureUserPlaceholder(), amount: priorAmount, status, createdAt: 'before'}]});
    // The seeded creditor is the authenticated owner; set it after the user exists.
    await fixture.wallet.collection('settlements').doc('old').update({toMemberId: fixture.user.uid});
    const result = await call(fixture.user, fixture.reconciliationId);
    assert.equal(result.http, 200, JSON.stringify(result.body));
    const old = (await fixture.wallet.collection('settlements').doc('old').get()).data();
    assert.equal(old.status, 'superseded');
    assert.equal(old.supersessionReason, 'Ajuste aprovado');
    const created = await fixture.wallet.collection('settlements').doc(`${fixture.reconciliationId}:debtor:${fixture.user.uid}`).get();
    assert.equal(created.exists, expected > 0);
    if (expected) assert.equal(created.data().amountCents, expected);
    assert.equal((await fixture.wallet.collection('settlementSupersessions').doc(`${fixture.reconciliationId}:old`).get()).exists, true);
  }
});

// A temporary stable value is replaced after the authenticated user is created.
function fixtureUserPlaceholder() { return 'owner-placeholder'; }

test('preserves settled agreements and creates only the remaining difference (including reverse)', async () => {
  for (const [settledCents, expectedCents] of [[4000, 6000], [10000, 0], [15000, -5000]]) {
    const fixture = await seed({amountCents: 10000, existing: [{id: 'paid', fromMemberId: 'debtor', toMemberId: 'owner-placeholder', amountCents: settledCents, amount: settledCents / 100, status: 'settled', createdAt: 'before', settledAt: 'before'}]});
    await fixture.wallet.collection('settlements').doc('paid').update({toMemberId: fixture.user.uid});
    const result = await call(fixture.user, fixture.reconciliationId);
    assert.equal(result.http, 200, JSON.stringify(result.body));
    assert.equal((await fixture.wallet.collection('settlements').doc('paid').get()).data().status, 'settled');
    const from = expectedCents < 0 ? fixture.user.uid : 'debtor';
    const to = expectedCents < 0 ? 'debtor' : fixture.user.uid;
    const created = await fixture.wallet.collection('settlements').doc(`${fixture.reconciliationId}:${from}:${to}`).get();
    assert.equal(created.exists, expectedCents !== 0);
    if (expectedCents) assert.equal(created.data().amountCents, Math.abs(expectedCents));
  }
});

test('is idempotent, rejects stale revisions, and recovers a failed partial attempt without duplicate effects', async () => {
  const fixture = await seed({operation: false});
  const failed = await call(fixture.user, fixture.reconciliationId);
  assert.notEqual(failed.http, 200);
  assert.equal((await db.doc(`settlementReconciliations/${fixture.reconciliationId}`).get()).data().status, 'failed');
  await db.doc(`financialOperations/${fixture.sourceOperationId}`).set({operationId: fixture.sourceOperationId, reason: 'Ajuste aprovado', state: 'applied'});
  const applied = await call(fixture.user, fixture.reconciliationId);
  const retry = await call(fixture.user, fixture.reconciliationId);
  assert.equal(applied.http, 200, JSON.stringify(applied.body));
  assert.equal(retry.http, 200, JSON.stringify(retry.body));
  assert.equal(retry.body.result.idempotent, true);
  const settlements = await fixture.wallet.collection('settlements').get();
  assert.equal(settlements.size, 1);
  const stale = await seed({revision: 1});
  await stale.wallet.collection('transactions').doc(stale.transactionId).update({financialRevision: 2});
  const staleResult = await call(stale.user, stale.reconciliationId);
  assert.equal(staleResult.http, 200, JSON.stringify(staleResult.body));
  assert.equal(staleResult.body.result.reconciliation.status, 'failed');
  assert.equal((await stale.wallet.collection('settlements').get()).size, 0);
});

test('serializes concurrent revisions: only the current projection is applied once', async () => {
  const current = await seed({revision: 2});
  const staleId = `${current.walletId}:${current.transactionId}:1`;
  const staleOperationId = `${current.transactionId}:financial-amendment:1`;
  await db.doc(`financialOperations/${staleOperationId}`).set({operationId: staleOperationId, reason: 'Primeira revisão', state: 'applied'});
  await db.doc(`settlementReconciliations/${staleId}`).set({
    walletId: current.walletId, transactionId: current.transactionId, financialRevision: 1,
    sourceRevision: `${current.transactionId}:1`, operationId: staleOperationId, status: 'pending',
  });

  const [oldResult, currentResult] = await Promise.all([
    call(current.user, staleId),
    call(current.user, current.reconciliationId),
  ]);
  assert.equal(oldResult.http, 200, JSON.stringify(oldResult.body));
  assert.equal(currentResult.http, 200, JSON.stringify(currentResult.body));
  assert.equal(oldResult.body.result.reconciliation.status, 'failed');
  const settlements = await current.wallet.collection('settlements').get();
  assert.equal(settlements.size, 1);
  assert.equal(settlements.docs[0].id, `${current.reconciliationId}:debtor:${current.user.uid}`);
});

test('supersedes the prior projection across sequential financial revisions', async () => {
  const first = await seed({amountCents: 10000, revision: 1});
  assert.equal((await call(first.user, first.reconciliationId)).http, 200);
  await first.wallet.collection('transactions').doc(first.transactionId).update({
    financialRevision: 2,
    value: 150,
    memberShares: {debtor: 150},
  });
  const secondId = `${first.walletId}:${first.transactionId}:2`;
  const secondOperationId = `${first.transactionId}:financial-amendment:2`;
  await db.doc(`financialOperations/${secondOperationId}`).set({operationId: secondOperationId, reason: 'Segunda revisão', state: 'applied'});
  await db.doc(`settlementReconciliations/${secondId}`).set({
    walletId: first.walletId, transactionId: first.transactionId, financialRevision: 2,
    sourceRevision: `${first.transactionId}:2`, operationId: secondOperationId, status: 'pending',
  });
  const second = await call(first.user, secondId);
  assert.equal(second.http, 200, JSON.stringify(second.body));
  const prior = await first.wallet.collection('settlements').doc(`${first.reconciliationId}:debtor:${first.user.uid}`).get();
  const replacement = await first.wallet.collection('settlements').doc(`${secondId}:debtor:${first.user.uid}`).get();
  assert.equal(prior.data().status, 'superseded');
  assert.equal(replacement.data().amountCents, 15000);
  assert.equal((await first.wallet.collection('settlementSupersessions').doc(`${secondId}:${prior.id}`).get()).exists, true);
});
