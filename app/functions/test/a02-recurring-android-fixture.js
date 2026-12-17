'use strict';

const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {settlementSourceToken} = require('../settlement-source');

assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
admin.initializeApp({projectId: 'demo-orbit-security'});

const walletId = 'a02-recurring-r4-wallet';
const templateId = 'a02-recurring-r4-template';
const date = '2026-12-11T00:00:00.000Z';
const occurrenceId = `${templateId}-${date}`;
const payerUid = 'a02-recurring-r4-payer';
const receiverUid = 'a02-recurring-r4-receiver';
const outsiderUid = 'a02-recurring-r4-outsider';

async function inspect(db, phase) {
  const wallet = db.doc(`wallets/${walletId}`);
  const token = settlementSourceToken('recurring-settlement', occurrenceId);
  const reconciliationId = `${walletId}:source:${token}`;
  const [payer, receiver, walletDoc, template, occurrence, operation, source,
    reconciliation, reconciliationOperation, settlements,
    supersessions] = await Promise.all([
    db.doc(`users/${payerUid}/wallets/principal`).get(),
    db.doc(`users/${receiverUid}/wallets/principal`).get(), wallet.get(),
    wallet.collection('transactions').doc(templateId).get(),
    wallet.collection('transactions').doc(occurrenceId).get(),
    db.doc(`financialOperations/${occurrenceId}:wallet-impact:v1`).get(),
    wallet.collection('settlementSources').doc(token).get(),
    db.doc(`settlementReconciliations/${reconciliationId}`).get(),
    db.doc(`financialOperations/${reconciliationId}:settlement-reconciliation`).get(),
    wallet.collection('settlements').get(),
    wallet.collection('settlementSupersessions').get(),
  ]);
  const committed = phase !== '--before';
  const recovered = phase === '--recovered';
  assert.equal(payer.data()?.balance, committed ? 93.57 : 100);
  assert.equal(receiver.data()?.balance, 50);
  assert.equal(template.exists, true);
  assert.equal(template.data()?.financialStatus, 'pending');
  assert.equal(occurrence.exists, committed);
  assert.equal(operation.exists, committed);
  assert.equal(source.exists, committed);
  assert.equal(reconciliation.exists, committed);
  assert.equal(reconciliationOperation.exists, recovered);
  assert.equal(settlements.size, recovered ? 1 : 0);
  assert.equal(supersessions.size, 0);
  assert.equal(walletDoc.data()?.settlementGraphRevision ?? 0, committed ? 1 : 0);
  assert.equal(walletDoc.data()?.pendingSettlementReconciliationId ?? null,
    committed && !recovered ? reconciliationId : null);
  if (committed) {
    assert.equal(occurrence.data()?.id, occurrenceId);
    assert.equal(occurrence.data()?.isRecurring, false);
    assert.equal(occurrence.data()?.financialStatus, 'settled');
    assert.equal(occurrence.data()?.date, date);
    assert.equal(operation.data()?.transactionPath,
      `wallets/${walletId}/transactions/${occurrenceId}`);
    assert.equal(operation.data()?.state, 'applied');
    assert.equal(source.data()?.graphRevision, 1);
    assert.equal(source.data()?.sourceKey, occurrenceId);
    assert.equal(reconciliation.data()?.graphRevision, 1);
    assert.equal(reconciliation.data()?.status, recovered ? 'applied' : 'pending');
  }
  if (recovered) {
    assert.equal(walletDoc.data()?.lastAppliedSettlementReconciliationId, reconciliationId);
    assert.equal(settlements.docs[0].data()?.amountCents, 643);
  }
  const ledgerCount = Number(operation.exists) + Number(reconciliationOperation.exists);
  process.stdout.write(`A02_RECURRING_FINANCE_${phase.slice(2).toUpperCase()}_PASS payer=${payer.data()?.balance} receiver=50 occurrence=${Number(occurrence.exists)} ledger=${ledgerCount} source=${Number(source.exists)} reconciliation=${reconciliation.data()?.status ?? 'none'} settlements=${settlements.size} revision=${walletDoc.data()?.settlementGraphRevision ?? 0}\n`);
}

async function main() {
  const db = admin.firestore();
  const phase = process.argv[2];
  if (['--before', '--committed', '--recovered'].includes(phase)) {
    await inspect(db, phase);
    return;
  }
  assert.equal(phase, '--seed');
  const auth = admin.auth();
  const wallet = db.doc(`wallets/${walletId}`);
  assert.equal((await wallet.get()).exists, false);
  for (const [uid, role] of [[payerUid, 'payer'], [receiverUid, 'receiver'],
    [outsiderUid, 'outsider']]) {
    await auth.createUser({uid, email: `a02-recurring-r4-${role}@example.test`,
      password: 'OrbitA02Demo2026!', emailVerified: true});
    await db.doc(`users/${uid}`).create({uid});
  }
  await db.doc(`users/${payerUid}/wallets/principal`).create({
    id: 'principal', type: 'individual', ownerId: payerUid,
    memberIds: [payerUid], balance: 100});
  await db.doc(`users/${receiverUid}/wallets/principal`).create({
    id: 'principal', type: 'individual', ownerId: receiverUid,
    memberIds: [receiverUid], balance: 50});
  await wallet.create({id: walletId, name: 'A02 recorrência', type: 'shared',
    ownerId: payerUid, memberIds: [payerUid, receiverUid], balance: 0});
  await wallet.collection('transactions').doc(templateId).create({
    id: templateId, walletId, type: 'expense', value: 6.43,
    date: '2026-11-11T00:00:00.000Z', financialStatus: 'pending', isRecurring: true,
    recurringId: templateId, paymentMethod: 'pix', paymentSourceId: 'principal',
    paidByMemberId: payerUid, createdByUserId: payerUid,
    memberShares: {[receiverUid]: 6.43}, confirmationStatus: 'accepted',
    category: 'Mercado', subcategory: 'Geral', description: 'A02 recorrência',
  });
  process.stdout.write(`A02_RECURRING_FIXTURE_PASS wallet=${walletId} occurrence=${occurrenceId}\n`);
}

main().catch(error => {
  process.stderr.write(`${error.stack || error}\n`);
  process.exitCode = 1;
});
