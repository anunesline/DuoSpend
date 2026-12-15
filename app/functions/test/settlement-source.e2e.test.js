'use strict';

const assert = require('node:assert/strict');
const {test} = require('node:test');
const {randomUUID} = require('node:crypto');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
const admin = require('firebase-admin');
admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();

async function actor() {
  const email = `${randomUUID()}@example.test`, password = 'OrbitDemo2026!';
  const {uid} = await admin.auth().createUser({email, password, emailVerified: true});
  const response = await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo', {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  assert.equal(response.status, 200);
  return {uid, token: (await response.json()).idToken};
}
async function call(user, name, data) {
  const response = await fetch(`http://127.0.0.1:5001/demo-orbit-security/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${user.token}`},
    body: JSON.stringify({data}),
  });
  const body = await response.json();
  return response.ok ? body.result : {denied: true, error: body.error?.message};
}
async function callUnauthenticated(name, data) {
  const response = await fetch(`http://127.0.0.1:5001/demo-orbit-security/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json'}, body: JSON.stringify({data}),
  });
  return {status: response.status, body: await response.json()};
}
async function discardCallableResponse(user, name, data) {
  const response = await fetch(`http://127.0.0.1:5001/demo-orbit-security/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${user.token}`},
    body: JSON.stringify({data}),
  });
  await response.body?.cancel();
}

test('shared financial source and pending reconciliation commit atomically and replay safely', async () => {
  const [payer, receiver, outsider] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const source = db.doc(`users/${payer.uid}/wallets/principal`);
  const txId = randomUUID();
  await Promise.all([
    wallet.create({type: 'shared', ownerId: payer.uid, memberIds: [payer.uid, receiver.uid]}),
    source.create({type: 'individual', ownerId: payer.uid, balance: 100}),
  ]);
  const payload = {transactionWalletId: wallet.id, financialWalletId: 'principal', transactions: [{
    id: txId, walletId: wallet.id, type: 'expense', value: 12.34,
    date: '2026-12-11T00:00:00.000Z', financialStatus: 'settled',
    paidByMemberId: payer.uid, createdByUserId: payer.uid,
    memberShares: {[receiver.uid]: 12.34}, confirmationStatus: 'accepted',
  }]};
  const created = await call(payer, 'createFinancialTransactions', payload);
  assert.equal(created.reconciliationStatus, 'pending');
  assert.equal((await wallet.get()).data().pendingSettlementReconciliationId, created.reconciliationId);
  assert.equal((await db.doc(`settlementReconciliations/${created.reconciliationId}`).get()).data().status, 'pending');
  assert.equal((await source.get()).data().balance, 87.66);
  const replay = await call(payer, 'createFinancialTransactions', payload);
  assert.equal(replay.idempotent, true);
  assert.equal((await source.get()).data().balance, 87.66);
  const reconcile = {walletId: wallet.id, sourceKind: 'financial-creation', sourceKey: txId};
  assert.equal((await call(outsider, 'reconcileSharedSettlementSource', reconcile)).denied, true);
  const [one, two] = await Promise.all([
    call(payer, 'reconcileSharedSettlementSource', reconcile),
    call(receiver, 'reconcileSharedSettlementSource', reconcile),
  ]);
  assert.deepEqual([one.idempotent, two.idempotent].sort(), [false, true]);
  const rows = await wallet.collection('settlements').get();
  assert.equal(rows.size, 1);
  assert.equal(rows.docs[0].data().amountCents, 1234);
  assert.equal((await source.get()).data().balance, 87.66);
  assert.equal((await wallet.collection('transactions').get()).size, 1);
});

test('new source preserves settled receipt and projects only the residual', async () => {
  const [payer, receiver] = await Promise.all([actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const source = db.doc(`users/${payer.uid}/wallets/principal`);
  await Promise.all([
    wallet.create({type: 'shared', ownerId: payer.uid, memberIds: [payer.uid, receiver.uid]}),
    source.create({type: 'individual', ownerId: payer.uid, balance: 100}),
  ]);
  async function create(value) {
    const id = randomUUID();
    const result = await call(payer, 'createFinancialTransactions', {
      transactionWalletId: wallet.id, financialWalletId: 'principal',
      transactions: [{id, walletId: wallet.id, type: 'expense', value,
        date: '2026-12-11T00:00:00.000Z', financialStatus: 'settled',
        paidByMemberId: payer.uid, createdByUserId: payer.uid,
        memberShares: {[receiver.uid]: value}, confirmationStatus: 'accepted'}],
    });
    assert.equal(result.reconciliationStatus, 'pending');
    const projection = await call(payer, 'reconcileSharedSettlementSource', {
      walletId: wallet.id, sourceKind: 'financial-creation', sourceKey: id});
    assert.equal(projection.status, 'applied');
    return projection;
  }
  const first = await create(12.34);
  const firstRef = wallet.collection('settlements').doc(first.settlementIds[0]);
  await firstRef.update({status: 'settled'});
  const second = await create(5);
  const firstAfter = (await firstRef.get()).data();
  assert.equal(firstAfter.status, 'settled');
  assert.equal(firstAfter.amountCents, 1234);
  const secondAfter = (await wallet.collection('settlements').doc(second.settlementIds[0]).get()).data();
  assert.equal(secondAfter.amountCents, 500);
  assert.equal(secondAfter.status, 'pending');
  assert.equal((await wallet.collection('settlements').get()).size, 2);
});

test('unposted pending transaction does not create an obligation before settlement', async () => {
  const [payer, receiver] = await Promise.all([actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const source = db.doc(`users/${payer.uid}/wallets/principal`);
  await wallet.create({type: 'shared', ownerId: payer.uid,
    memberIds: [payer.uid, receiver.uid]});
  await source.create({type: 'individual', ownerId: payer.uid, balance: 100});
  const id = randomUUID();
  const payload = {
    sharedWalletId: wallet.id, transactions: [{id, walletId: wallet.id,
      type: 'expense', value: 7.25, date: '2026-12-11T00:00:00.000Z',
      financialStatus: 'pending', paidByMemberId: payer.uid,
      createdByUserId: payer.uid, memberShares: {[receiver.uid]: 7.25}}],
  };
  const created = await call(payer, 'createUnpostedTransactions', payload);
  assert.equal(created.reconciliationStatus, 'notRequired');
  assert.equal((await wallet.collection('transactions').doc(id).get()).exists, true);
  assert.equal((await wallet.collection('settlements').get()).size, 0);
  assert.equal((await db.collection('settlementReconciliations')
    .where('walletId', '==', wallet.id).get()).size, 0);
  assert.equal((await source.get()).data().balance, 100);
  assert.equal((await call(payer, 'createUnpostedTransactions', payload)).reconciliationStatus, 'notRequired');
  assert.equal((await call(payer, 'createUnpostedTransactions', {...payload,
    transactions: [{...payload.transactions[0], value: 8}]})).denied, true);

  const settle = {transactionWalletId: wallet.id, financialWalletId: 'principal',
    transactionId: id};
  const applied = await call(payer, 'settleFinancialObligation', settle);
  assert.equal(applied.denied, undefined, JSON.stringify(applied));
  assert.equal(applied.reconciliationStatus, 'pending');
  assert.equal((await source.get()).data().balance, 92.75);
  const pending = (await db.doc(`settlementReconciliations/${applied.reconciliationId}`).get()).data();
  assert.equal(pending.status, 'pending');
  assert.equal(pending.graphRevision, 1);
  assert.equal((await wallet.get()).data().pendingSettlementReconciliationId, applied.reconciliationId);
  assert.equal((await call(payer, 'settleFinancialObligation', settle)).idempotent, true);
  assert.equal((await source.get()).data().balance, 92.75);
  const recovered = await call(receiver, 'reconcileSharedSettlementSource', {
    walletId: wallet.id, sourceKind: 'obligation-settlement', sourceKey: id});
  assert.equal(recovered.status, 'applied');
  assert.equal((await wallet.collection('settlements').get()).size, 1);
  assert.equal((await wallet.collection('settlements').get()).docs[0].data().amountCents, 725);
  assert.equal((await call(receiver, 'reconcileSharedSettlementSource', {
    walletId: wallet.id, sourceKind: 'obligation-settlement', sourceKey: id})).idempotent, true);
  assert.equal((await db.doc(`financialOperations/${id}:wallet-impact:v1`).get()).exists, true);
});

test('recurring occurrence stages its own revision and replays without another debit', async () => {
  const [payer, receiver, outsider] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const source = db.doc(`users/${payer.uid}/wallets/principal`);
  await Promise.all([
    wallet.create({type: 'shared', ownerId: payer.uid, memberIds: [payer.uid, receiver.uid]}),
    source.create({type: 'individual', ownerId: payer.uid, balance: 100}),
  ]);
  const templateId = randomUUID();
  const date = '2026-12-11T00:00:00.000Z';
  const occurrenceId = `${templateId}-${date}`;
  await wallet.collection('transactions').doc(templateId).create({
    id: templateId, walletId: wallet.id, type: 'expense', value: 6.43,
    date, financialStatus: 'pending', isRecurring: true,
    recurringId: templateId, paymentMethod: 'pix',
    paidByMemberId: payer.uid, createdByUserId: payer.uid,
    memberShares: {[receiver.uid]: 6.43}, confirmationStatus: 'accepted',
  });
  const payload = {transactionWalletId: wallet.id, financialWalletId: 'principal',
    recurringTemplateId: templateId, occurrenceId, occurrenceDate: date};
  assert.notEqual((await callUnauthenticated('settleRecurringOccurrence', payload)).status, 200);
  assert.equal((await call(outsider, 'settleRecurringOccurrence', payload)).denied, true);
  await discardCallableResponse(payer, 'settleRecurringOccurrence', payload);
  const first = await call(payer, 'settleRecurringOccurrence', payload);
  assert.equal(first.idempotent, true);
  const reconciliationId = (await wallet.get()).data().pendingSettlementReconciliationId;
  const pending = (await db.doc(`settlementReconciliations/${reconciliationId}`).get()).data();
  assert.equal(pending.status, 'pending');
  assert.equal(pending.graphRevision, 1);
  assert.equal((await wallet.get()).data().pendingSettlementReconciliationId, reconciliationId);
  assert.equal((await source.get()).data().balance, 93.57);
  assert.equal((await call(payer, 'settleRecurringOccurrence', payload)).idempotent, true);
  assert.equal((await call(payer, 'settleRecurringOccurrence', {...payload,
    settledAt: '2026-12-12T00:00:00.000Z'})).denied, true);
  assert.equal((await call(payer, 'settleRecurringOccurrence', {...payload,
    occurrenceDate: '2026-12-12T00:00:00.000Z'})).denied, true);
  assert.equal((await call(payer, 'settleRecurringOccurrence', {...payload,
    occurrenceId: `${templateId}-2026-12-12T00:00:00.000Z`})).denied, true);
  assert.equal((await call(receiver, 'settleRecurringOccurrence', payload)).denied, true);
  const alternate = db.collection('wallets').doc();
  await alternate.create({type: 'individual', ownerId: payer.uid, balance: 100});
  assert.equal((await call(payer, 'settleRecurringOccurrence', {...payload,
    financialWalletId: alternate.id})).denied, true);
  assert.equal((await call(payer, 'settleRecurringOccurrence', {...payload,
    transactionWalletId: alternate.id})).denied, true);
  assert.equal((await source.get()).data().balance, 93.57);
  assert.equal((await alternate.get()).data().balance, 100);
  assert.equal((await wallet.collection('transactions').get()).size, 2);
  const projection = await call(payer, 'reconcileSharedSettlementSource', {
    walletId: wallet.id, sourceKind: 'recurring-settlement', sourceKey: occurrenceId});
  assert.equal(projection.status, 'applied');
  const rows = await wallet.collection('settlements').get();
  assert.equal(rows.size, 1);
  assert.equal(rows.docs[0].data().amountCents, 643);
  assert.equal((await wallet.collection('transactions').doc(occurrenceId).get()).exists, true);
  assert.equal((await db.doc(`financialOperations/${occurrenceId}:wallet-impact:v1`).get()).exists, true);
  assert.equal((await source.get()).data().balance, 93.57);
  assert.equal((await alternate.get()).data().balance, 100);
  await wallet.update({memberIds: [receiver.uid]});
  assert.equal((await call(payer, 'settleRecurringOccurrence', payload)).denied, true);
  assert.equal((await source.get()).data().balance, 93.57);
});

test('shared reversal supersedes only pending settlement and restores one net debit', async () => {
  const [payer, receiver, outsider] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const source = db.doc(`users/${payer.uid}/wallets/principal`);
  await Promise.all([
    wallet.create({type: 'shared', ownerId: payer.uid, memberIds: [payer.uid, receiver.uid]}),
    source.create({type: 'individual', ownerId: payer.uid, balance: 100}),
  ]);
  const transactionId = randomUUID();
  const created = await call(payer, 'createFinancialTransactions', {
    transactionWalletId: wallet.id, financialWalletId: 'principal', transactions: [{
      id: transactionId, walletId: wallet.id, type: 'expense', value: 9.87,
      date: '2026-12-11T00:00:00.000Z', financialStatus: 'settled',
      paidByMemberId: payer.uid, createdByUserId: payer.uid,
      memberShares: {[receiver.uid]: 9.87}, confirmationStatus: 'accepted',
    }],
  });
  assert.equal(created.reconciliationStatus, 'pending');
  const initial = await call(payer, 'reconcileSharedSettlementSource', {
    walletId: wallet.id, sourceKind: 'financial-creation', sourceKey: transactionId});
  assert.equal(initial.status, 'applied');
  const firstSettlement = wallet.collection('settlements').doc(initial.settlementIds[0]);
  assert.equal((await firstSettlement.get()).data().amountCents, 987);
  const payload = {transactionId, transactionWalletId: wallet.id};
  assert.notEqual((await callUnauthenticated('reverseSettledTransaction', payload)).status, 200);
  assert.equal((await call(outsider, 'reverseSettledTransaction', payload)).denied, true);
  await discardCallableResponse(payer, 'reverseSettledTransaction', payload);
  const reversal = await call(payer, 'reverseSettledTransaction', payload);
  assert.equal(reversal.idempotent, true);
  const reconciliationId = (await wallet.get()).data().pendingSettlementReconciliationId;
  const pending = (await db.doc(`settlementReconciliations/${reconciliationId}`).get()).data();
  assert.equal(pending.graphRevision, 2);
  assert.equal(pending.status, 'pending');
  assert.equal((await source.get()).data().balance, 100);
  assert.equal((await call(payer, 'reverseSettledTransaction', payload)).idempotent, true);
  assert.equal((await call(receiver, 'reverseSettledTransaction', payload)).denied, true);
  const reversalOperationId = `${transactionId}:wallet-reversal:v1`;
  const result = await call(payer, 'reconcileSharedSettlementSource', {
    walletId: wallet.id, sourceKind: 'financial-reversal', sourceKey: reversalOperationId});
  assert.equal(result.denied, undefined, JSON.stringify(result));
  assert.equal(result.status, 'applied');
  assert.equal((await firstSettlement.get()).data().status, 'superseded');
  assert.equal((await wallet.collection('settlements').get()).size, 1);
  assert.equal((await source.get()).data().balance, 100);
  assert.equal((await wallet.collection('transactions').doc(transactionId).get()).data().financialStatus, 'reversed');
  await wallet.update({memberIds: [receiver.uid]});
  assert.equal((await call(payer, 'reverseSettledTransaction', payload)).denied, true);
  assert.equal((await source.get()).data().balance, 100);
});

test('shared amendment advances revision while preserving settled receipt and one net effect', async () => {
  const [payer, receiver, outsider] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const principal = db.doc(`users/${payer.uid}/wallets/principal`);
  const alternate = db.collection('wallets').doc();
  await Promise.all([
    wallet.create({type: 'shared', ownerId: payer.uid, memberIds: [payer.uid, receiver.uid]}),
    principal.create({type: 'individual', ownerId: payer.uid, balance: 100}),
    alternate.create({type: 'individual', ownerId: payer.uid, balance: 100}),
  ]);
  const transactionId = randomUUID();
  const created = await call(payer, 'createFinancialTransactions', {
    transactionWalletId: wallet.id, financialWalletId: 'principal', transactions: [{
      id: transactionId, walletId: wallet.id, type: 'expense', value: 10,
      date: '2026-12-11T00:00:00.000Z', financialStatus: 'settled',
      paymentMethod: 'pix', paidByMemberId: payer.uid, createdByUserId: payer.uid,
      memberShares: {[receiver.uid]: 10}, confirmationStatus: 'accepted',
    }],
  });
  assert.equal(created.reconciliationStatus, 'pending');
  const first = await call(payer, 'reconcileSharedSettlementSource', {
    walletId: wallet.id, sourceKind: 'financial-creation', sourceKey: transactionId});
  assert.equal(first.status, 'applied');
  const settledRef = wallet.collection('settlements').doc(first.settlementIds[0]);
  await settledRef.update({status: 'settled'});
  const payload = {transactionId, transactionWalletId: wallet.id,
    commandId: randomUUID(), expectedRevision: 0,
    amendment: {paymentSourceId: alternate.id}, reason: 'Fonte corrigida pelo pagador'};
  assert.notEqual((await callUnauthenticated('amendSettledTransaction', payload)).status, 200);
  assert.equal((await call(outsider, 'amendSettledTransaction', payload)).denied, true);
  await discardCallableResponse(payer, 'amendSettledTransaction', payload);
  const amendment = await call(payer, 'amendSettledTransaction', payload);
  assert.equal(amendment.idempotent, true);
  assert.equal(amendment.reconciliationStatus, 'pending');
  const record = (await db.doc(`settlementReconciliations/${amendment.reconciliationId}`).get()).data();
  assert.equal(record.status, 'pending');
  assert.equal(record.financialRevision, 1);
  assert.equal(record.graphRevision, 2);
  assert.equal((await wallet.get()).data().pendingSettlementReconciliationId, amendment.reconciliationId);
  assert.equal((await call(payer, 'amendSettledTransaction', payload)).idempotent, true);
  assert.equal((await call(receiver, 'amendSettledTransaction', payload)).denied, true);
  assert.equal((await call(payer, 'amendSettledTransaction', {...payload,
    amendment: {paymentSourceId: 'principal'}})).denied, true);
  const projection = await call(payer, 'reconcileSettlementAmendment', {
    reconciliationId: amendment.reconciliationId});
  assert.equal(projection.denied, undefined, JSON.stringify(projection));
  assert.equal(projection.reconciliation.status, 'applied');
  assert.equal((await settledRef.get()).data().status, 'settled');
  assert.equal((await wallet.collection('settlements').get()).size, 1);
  assert.equal((await principal.get()).data().balance, 100);
  assert.equal((await alternate.get()).data().balance, 90);
  assert.equal((await wallet.collection('transactions').doc(transactionId).get()).data().financialRevision, 1);
  await wallet.update({memberIds: [receiver.uid]});
  assert.equal((await call(payer, 'amendSettledTransaction', payload)).denied, true);
  assert.equal((await alternate.get()).data().balance, 90);
});

test('shared acceptance projects only the persisted accepted revision', async () => {
  const [payer, receiver, outsider] = await Promise.all([actor(), actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const principal = db.doc(`users/${payer.uid}/wallets/principal`);
  await Promise.all([
    wallet.create({type: 'shared', ownerId: payer.uid, memberIds: [payer.uid, receiver.uid]}),
    principal.create({type: 'individual', ownerId: payer.uid, balance: 100}),
  ]);
  const transactionId = randomUUID();
  const created = await call(payer, 'createFinancialTransactions', {
    transactionWalletId: wallet.id, financialWalletId: 'principal', transactions: [{
      id: transactionId, walletId: wallet.id, type: 'expense', value: 8.12,
      date: '2026-12-11T00:00:00.000Z', financialStatus: 'settled',
      paidByMemberId: payer.uid, createdByUserId: payer.uid,
      memberShares: {[receiver.uid]: 8.12}, confirmationStatus: 'pending',
      splitType: 'custom', purchaseFor: 'both',
    }],
  });
  assert.equal(created.reconciliationStatus, 'notRequired');
  assert.equal((await wallet.collection('settlements').get()).size, 0);
  assert.equal((await principal.get()).data().balance, 91.88);
  const payload = {transactionId, walletId: wallet.id, shared: true,
    patch: {confirmationStatus: 'accepted'}};
  assert.notEqual((await callUnauthenticated('updateTransactionDetails', payload)).status, 200);
  assert.equal((await call(outsider, 'updateTransactionDetails', payload)).denied, true);
  await discardCallableResponse(receiver, 'updateTransactionDetails', payload);
  const replay = await call(receiver, 'updateTransactionDetails', payload);
  assert.equal(replay.transaction.confirmationStatus, 'accepted');
  assert.equal((await call(payer, 'updateTransactionDetails', payload)).denied, true);
  assert.equal((await call(receiver, 'updateTransactionDetails', {...payload,
    patch: {confirmationStatus: 'rejected'}})).denied, true);
  const reconciliationId = (await wallet.get()).data().pendingSettlementReconciliationId;
  const record = (await db.doc(`settlementReconciliations/${reconciliationId}`).get()).data();
  assert.equal(record.graphRevision, 1);
  assert.equal(record.status, 'pending');
  assert.equal((await wallet.collection('transactions').doc(transactionId).get()).data().confirmationStatus, 'accepted');
  assert.equal((await call(receiver, 'updateTransactionDetails', payload)).transaction.confirmationStatus, 'accepted');
  const projection = await call(receiver, 'reconcileSharedSettlementSource', {
    walletId: wallet.id, sourceKind: 'shared-acceptance', sourceKey: transactionId});
  assert.equal(projection.status, 'applied');
  const settlements = await wallet.collection('settlements').get();
  assert.equal(settlements.size, 1);
  assert.equal(settlements.docs[0].data().amountCents, 812);
  assert.equal((await principal.get()).data().balance, 91.88);
  assert.equal((await db.doc(`financialOperations/${transactionId}:wallet-impact:v1`).get()).exists, true);
  await wallet.update({memberIds: [payer.uid]});
  assert.equal((await call(receiver, 'updateTransactionDetails', payload)).denied, true);
  assert.equal((await wallet.collection('settlements').get()).size, 1);
});

test('concurrent shared amendments accept one revision and preserve a settled receipt', async () => {
  const [payer, receiver] = await Promise.all([actor(), actor()]);
  const wallet = db.collection('wallets').doc();
  const principal = db.doc(`users/${payer.uid}/wallets/principal`);
  const alternateA = db.collection('wallets').doc();
  const alternateB = db.collection('wallets').doc();
  await Promise.all([
    wallet.create({type: 'shared', ownerId: payer.uid, memberIds: [payer.uid, receiver.uid]}),
    principal.create({type: 'individual', ownerId: payer.uid, balance: 100}),
    alternateA.create({type: 'individual', ownerId: payer.uid, balance: 100}),
    alternateB.create({type: 'individual', ownerId: payer.uid, balance: 100}),
  ]);
  const transactionId = randomUUID();
  const created = await call(payer, 'createFinancialTransactions', {
    transactionWalletId: wallet.id, financialWalletId: 'principal', transactions: [{
      id: transactionId, walletId: wallet.id, type: 'expense', value: 5,
      date: '2026-12-11T00:00:00.000Z', financialStatus: 'settled', paymentMethod: 'pix',
      paidByMemberId: payer.uid, memberShares: {[receiver.uid]: 5}, confirmationStatus: 'accepted',
    }],
  });
  assert.equal(created.reconciliationStatus, 'pending');
  const original = await call(payer, 'reconcileSharedSettlementSource', {
    walletId: wallet.id, sourceKind: 'financial-creation', sourceKey: transactionId});
  assert.equal(original.status, 'applied');
  const settledRef = wallet.collection('settlements').doc(original.settlementIds[0]);
  await settledRef.update({status: 'settled'});
  const base = {transactionId, transactionWalletId: wallet.id, expectedRevision: 0,
    reason: 'Correção concorrente da fonte'};
  const [left, right] = await Promise.all([
    call(payer, 'amendSettledTransaction', {...base, commandId: randomUUID(),
      amendment: {paymentSourceId: alternateA.id}}),
    call(payer, 'amendSettledTransaction', {...base, commandId: randomUUID(),
      amendment: {paymentSourceId: alternateB.id}}),
  ]);
  const winners = [left, right].filter(result => !result.denied);
  assert.equal(winners.length, 1, JSON.stringify([left, right]));
  const winner = winners[0];
  assert.equal(winner.reconciliationStatus, 'pending');
  assert.equal((await db.doc(`settlementReconciliations/${winner.reconciliationId}`).get()).data().graphRevision, 2);
  const projected = await call(payer, 'reconcileSettlementAmendment', {
    reconciliationId: winner.reconciliationId});
  assert.equal(projected.reconciliation.status, 'applied');
  assert.equal((await settledRef.get()).data().status, 'settled');
  assert.equal((await wallet.collection('settlements').get()).size, 1);
  assert.equal((await wallet.collection('transactions').doc(transactionId).get()).data().financialRevision, 1);
  const balances = [(await principal.get()).data().balance,
    (await alternateA.get()).data().balance, (await alternateB.get()).data().balance];
  assert.equal(balances[0], 100);
  assert.deepEqual(balances.slice(1).sort((a, b) => a - b), [95, 100]);
});
