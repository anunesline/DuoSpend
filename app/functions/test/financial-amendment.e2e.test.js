'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');

const projectId = process.env.GCLOUD_PROJECT || 'demo-orbit-security';
if (!admin.apps.length) admin.initializeApp({projectId});
const db = admin.firestore();
const auth = admin.auth();
const authBase = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const callableUrl = `http://127.0.0.1:5001/${projectId}/us-central1/amendSettledTransaction`;
let sequence = 0;

async function createUser() {
  sequence += 1;
  const email = `amendment-${Date.now()}-${sequence}@example.test`;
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

async function call(user, transactionId, commandId, expectedRevision, amendment, reason = 'Correção conferida') {
  const response = await fetch(callableUrl, {
    method: 'POST',
    headers: {'content-type': 'application/json', authorization: `Bearer ${user.idToken}`},
    body: JSON.stringify({data: {
      transactionId, transactionWalletId: 'principal', commandId: `${transactionId}:${commandId}`,
      expectedRevision, amendment, reason,
    }}),
  });
  return {http: response.status, body: await response.json()};
}

async function seed(user, transactionId, {value = 100, sourceId = 'principal'} = {}) {
  const transactionRef = db.doc(`users/${user.uid}/transactions/${transactionId}`);
  const sourceRef = sourceId === 'principal'
    ? db.doc(`users/${user.uid}/wallets/principal`)
    : db.doc(`wallets/${sourceId}`);
  await db.doc(`users/${user.uid}/wallets/principal`).set({ownerId: user.uid, type: 'individual', balance: 900});
  if (sourceId !== 'principal') await sourceRef.set({ownerId: user.uid, type: 'individual', balance: 900});
  await transactionRef.set({
    id: transactionId, walletId: 'principal', type: 'expense', value,
    financialStatus: 'settled', paymentSourceId: sourceId, paidByMemberId: user.uid,
    paymentMethod: 'pix', financialRevision: 0,
  });
  await db.doc(`financialOperations/${transactionId}:wallet-impact:v1`).set({
    operationId: `${transactionId}:wallet-impact:v1`, transactionId, sourceId, amount: value,
    direction: 'debit', state: 'applied',
  });
  return {transactionRef, sourceRef};
}

test('amends amount once, records an immutable revision, and retries idempotently', async () => {
  const user = await createUser();
  const transactionId = `amount-${user.uid}`;
  const refs = await seed(user, transactionId);
  const marker = db.doc(`personalFinancialResets/${user.uid}`);
  await marker.set({status: 'running'});
  const blocked = await call(user, transactionId, 'amount-command', 0, {amount: 125.5});
  assert.equal(blocked.body.error?.message, 'personal_financial_reset_in_progress');
  assert.equal((await refs.sourceRef.get()).data().balance, 900);
  assert.equal((await refs.transactionRef.get()).data().financialRevision, 0);
  assert.equal((await db.doc(`financialOperations/${transactionId}:financial-amendment:1`).get()).exists, false);
  await marker.update({status: 'completed'});
  const first = await call(user, transactionId, 'amount-command', 0, {amount: 125.5});
  const retry = await call(user, transactionId, 'amount-command', 0, {amount: 125.5});
  assert.equal(first.http, 200, JSON.stringify(first.body));
  assert.equal(retry.http, 200, JSON.stringify(retry.body));
  assert.equal(retry.body.result.idempotent, true);
  assert.equal((await refs.sourceRef.get()).data().balance, 874.5);
  const transaction = (await refs.transactionRef.get()).data();
  assert.equal(transaction.financialRevision, 1);
  const operation = (await db.doc(`financialOperations/${transactionId}:financial-amendment:1`).get()).data();
  assert.equal(operation.previousFinancialState.amountCents, 10000);
  assert.equal(operation.nextFinancialState.amountCents, 12550);
  assert.deepEqual(operation.effects, [{instrumentType: 'wallet', instrumentId: 'principal', deltaCents: -2550}]);
  assert.equal(operation.reason, 'Correção conferida');
  assert.equal(operation.actorUserId, user.uid);
  assert.ok(operation.occurredAt);
});

test('reset ordering with amendment preserves exactly one effect', async () => {
  const {exerciseFinancialResetOrder} = require('./reset-race-fixture');
  for (const order of ['finance-first', 'reset-first', 'simultaneous']) {
    const user = await createUser();
    const id = `reset-amend-${user.uid}`;
    const {sourceRef, transactionRef} = await seed(user, id);
    await exerciseFinancialResetOrder({db, user, order, operation: 'amend',
      perform: () => call(user, id, `race-amend-${user.uid}`, 0, {amount: 120}),
      verify: async applied => {
        assert.equal((await sourceRef.get()).data().balance, applied ? 880 : 900);
        assert.equal((await transactionRef.get()).data().financialRevision, applied ? 1 : 0);
        assert.equal((await db.doc(`financialOperations/${id}:financial-amendment:1`).get()).exists, applied);
      }});
  }
});

test('rejects a financial amendment without a user-provided reason', async () => {
  const user = await createUser();
  const transactionId = `reason-${user.uid}`;
  const refs = await seed(user, transactionId);
  const result = await call(user, transactionId, 'missing-reason', 0, {amount: 110}, '   ');
  assert.notEqual(result.http, 200);
  assert.equal((await refs.sourceRef.get()).data().balance, 900);
  assert.equal((await refs.transactionRef.get()).data().financialRevision, 0);
});

test('moves a settled expense to another source atomically', async () => {
  const user = await createUser();
  const transactionId = `source-${user.uid}`;
  const refs = await seed(user, transactionId);
  const alternative = `alternative-${user.uid}`;
  const alternativeRef = db.doc(`wallets/${alternative}`);
  await alternativeRef.set({ownerId: user.uid, type: 'individual', balance: 700});
  const result = await call(user, transactionId, 'source-command', 0, {paymentSourceId: alternative, paidByMemberId: user.uid});
  assert.equal(result.http, 200, JSON.stringify(result.body));
  assert.equal((await refs.sourceRef.get()).data().balance, 1000);
  assert.equal((await alternativeRef.get()).data().balance, 600);
  assert.equal((await refs.transactionRef.get()).data().paymentSourceId, alternative);
});

test('rejects stale revisions and conflicting command replays without a second balance effect', async () => {
  const user = await createUser();
  const transactionId = `conflict-${user.uid}`;
  const refs = await seed(user, transactionId);
  assert.equal((await call(user, transactionId, 'first-command', 0, {amount: 110})).http, 200);
  const stale = await call(user, transactionId, 'stale-command', 0, {amount: 120});
  const conflict = await call(user, transactionId, 'first-command', 0, {amount: 120});
  assert.notEqual(stale.http, 200);
  assert.notEqual(conflict.http, 200);
  assert.equal((await refs.sourceRef.get()).data().balance, 890);
  assert.equal((await refs.transactionRef.get()).data().financialRevision, 1);
});

test('allows a metadata-only amendment for a legacy settled record without ledger evidence', async () => {
  const user = await createUser();
  const transactionId = `legacy-${user.uid}`;
  const refs = await seed(user, transactionId);
  await db.doc(`financialOperations/${transactionId}:wallet-impact:v1`).delete();
  const result = await call(user, transactionId, 'legacy-metadata', 0, {description: 'Descrição corrigida'});
  assert.equal(result.http, 200, JSON.stringify(result.body));
  assert.equal((await refs.sourceRef.get()).data().balance, 900);
  const transaction = (await refs.transactionRef.get()).data();
  assert.equal(transaction.description, 'Descrição corrigida');
  assert.equal(transaction.financialRevision, 1);
  const blocked = await call(user, transactionId, 'legacy-financial', 1, {amount: 110});
  assert.notEqual(blocked.http, 200);
});

test('materializes shared-wallet reconciliation as pending instead of a completed operation', async () => {
  const user = await createUser();
  const transactionId = `shared-${user.uid}`;
  const walletId = `shared-wallet-${user.uid}`;
  const transactionRef = db.doc(`wallets/${walletId}/transactions/${transactionId}`);
  await db.doc(`wallets/${walletId}`).set({ownerId: user.uid, type: 'shared', memberIds: [user.uid], balance: 900});
  await transactionRef.set({
    id: transactionId, walletId, type: 'expense', value: 100, financialStatus: 'settled',
    paymentSourceId: walletId, paidByMemberId: user.uid, paymentMethod: 'pix', financialRevision: 0,
  });
  await db.doc(`financialOperations/${transactionId}:wallet-impact:v1`).set({
    operationId: `${transactionId}:wallet-impact:v1`, transactionId, sourceId: walletId,
    amount: 100, direction: 'debit', state: 'applied',
  });
  const response = await fetch(callableUrl, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${user.idToken}`},
    body: JSON.stringify({data: {transactionId, transactionWalletId: walletId,
      commandId: `${transactionId}:shared-command`, expectedRevision: 0,
      amendment: {amount: 110}, reason: 'Correção compartilhada'}}),
  });
  const result = await response.json();
  assert.equal(response.status, 200, JSON.stringify(result));
  assert.equal(result.result.completed, false);
  assert.equal(result.result.reconciliationStatus, 'pending');
  assert.equal(result.result.reconciliationId, `${walletId}:${transactionId}:1`);
  const retry = await fetch(callableUrl, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${user.idToken}`},
    body: JSON.stringify({data: {transactionId, transactionWalletId: walletId,
      commandId: `${transactionId}:shared-command`, expectedRevision: 0,
      amendment: {amount: 110}, reason: 'Correção compartilhada'}}),
  });
  const retryResult = await retry.json();
  assert.equal(retry.status, 200, JSON.stringify(retryResult));
  assert.equal(retryResult.result.idempotent, true);
  assert.equal(retryResult.result.completed, false);
  assert.equal(retryResult.result.reconciliationId, `${walletId}:${transactionId}:1`);
  const reconciliation = await db.doc(`settlementReconciliations/${walletId}:${transactionId}:1`).get();
  assert.equal(reconciliation.data().status, 'pending');
  assert.equal(reconciliation.data().graphRevision, 1);
  assert.equal((await db.doc(`wallets/${walletId}`).get()).data()
    .pendingSettlementReconciliationId, reconciliation.id);
  const recovery = await fetch(`http://127.0.0.1:5001/${projectId}/us-central1/recoverSharedSettlementSource`, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${user.idToken}`},
    body: JSON.stringify({data: {walletId}}),
  });
  const recoveryBody = await recovery.json();
  assert.equal(recovery.status, 200, JSON.stringify(recoveryBody));
  assert.equal(recoveryBody.result.status, 'pending');
  assert.equal(recoveryBody.result.reconciliationId, reconciliation.id);
  const principal = db.doc(`users/${user.uid}/wallets/principal`);
  await principal.set({type: 'individual', ownerId: user.uid, balance: 100});
  const nextId = `new-source-${user.uid}`;
  const sourceResponse = await fetch(`http://127.0.0.1:5001/${projectId}/us-central1/createFinancialTransactions`, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${user.idToken}`},
    body: JSON.stringify({data: {transactionWalletId: walletId,
      financialWalletId: 'principal', transactions: [{id: nextId, walletId,
        type: 'expense', value: 5, date: '2026-12-11T00:00:00.000Z',
        financialStatus: 'settled', paidByMemberId: user.uid,
        createdByUserId: user.uid, memberShares: {[user.uid]: 5},
        confirmationStatus: 'accepted'}]}}),
  });
  assert.equal(sourceResponse.status, 200, JSON.stringify(await sourceResponse.json()));
  assert.equal((await reconciliation.ref.get()).data().status, 'superseded');
  const oldReplay = await fetch(`http://127.0.0.1:5001/${projectId}/us-central1/reconcileSettlementAmendment`, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${user.idToken}`},
    body: JSON.stringify({data: {reconciliationId: reconciliation.id}}),
  });
  const oldReplayBody = await oldReplay.json();
  assert.equal(oldReplay.status, 200, JSON.stringify(oldReplayBody));
  assert.equal(oldReplayBody.result.reconciliation.status, 'superseded');
  assert.equal((await db.collection(`wallets/${walletId}/settlements`).get()).size, 0);
});
