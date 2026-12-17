'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');

const projectId = process.env.GCLOUD_PROJECT || 'demo-orbit-security';
if (!admin.apps.length) admin.initializeApp({projectId});
const db = admin.firestore();
const auth = admin.auth();
const authBase = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
let sequence = 0;

async function user() {
  sequence += 1;
  const email = `recovery-${Date.now()}-${sequence}@example.test`;
  const password = 'OrbitTest123!';
  const created = await auth.createUser({email, password, emailVerified: true});
  const response = await fetch(`${authBase}/accounts:signInWithPassword?key=demo`, {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  return {uid: created.uid, idToken: (await response.json()).idToken};
}

async function call(name, idToken, data) {
  const response = await fetch(`http://127.0.0.1:5001/${projectId}/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${idToken}`},
    body: JSON.stringify({data}),
  });
  return {status: response.status, body: await response.json()};
}

async function fixture({appliedCents = 15000, targetStatus = 'paid', cardState = 'active'} = {}) {
  const owner = await user();
  const suffix = `${Date.now()}-${sequence}`;
  const cardId = `recovery-card-${suffix}`;
  const sourceInvoiceId = '2026-10';
  const targetInvoiceId = '2026-11';
  const transactionId = `purchase-${suffix}`;
  const creditId = `${cardId}:${sourceInvoiceId}:credit:3`;
  const applicationId = `${creditId}:to:${targetInvoiceId}:1`;
  await db.doc(`users/${owner.uid}/wallets/principal`).set({ownerId: owner.uid,
    type: 'individual', balance: 5000});
  await db.doc(`creditCards/${cardId}`).set({id: cardId, ownerMemberId: owner.uid,
    modality: 'credit', isActive: cardState === 'active', lifecycleStatus: cardState,
    usedLimit: 0, creditRecoveryRevision: 0});
  await db.doc(`creditCards/${cardId}/invoices/${sourceInvoiceId}`).set({id: sourceInvoiceId,
    cardId, ownerMemberId: owner.uid, status: 'reopened', total: 800,
    obligationAmountCents: 80000, paymentsAppliedCents: 100000, residualAmountCents: -20000,
    generatedCreditCents: 20000, creditAmountCents: 20000, invoiceRevision: 3,
    lastPaymentId: 'payment-original'});
  await db.doc(`creditCards/${cardId}/charges/${transactionId}`).set({transactionId,
    invoiceId: sourceInvoiceId, amount: 800, amountCents: 80000, currentAmountCents: 80000});
  await db.doc(`users/${owner.uid}/transactions/${transactionId}`).set({id: transactionId,
    walletId: 'principal', type: 'expense', value: 800, paymentMethod: 'creditCard',
    paymentSourceId: cardId, paidByMemberId: owner.uid, financialStatus: 'invoice',
    isSettledByInvoice: true, memberShares: {}, responsibilityStatus: null,
    financialRevision: 1});
  await db.doc(`creditCards/${cardId}/credits/${creditId}`).set({creditId, cardId,
    sourceInvoiceId, sourcePaymentId: 'payment-original', sourceCorrectionId: 'correction-1',
    sourceRevision: 3, originalAmountCents: 20000, creditKind: 'normal', immutable: true,
    createdAt: '2026-10-20T00:00:00.000Z'});
  await db.doc(`creditCards/${cardId}/invoices/${targetInvoiceId}`).set({id: targetInvoiceId,
    cardId, ownerMemberId: owner.uid, status: targetStatus, obligationAmountCents: appliedCents,
    paymentsAppliedCents: 0, creditsAppliedCents: appliedCents, residualAmountCents: 0,
    memberShares: {preserved: appliedCents}, invoiceRevision: 1});
  if (appliedCents > 0) await db.doc(`creditCards/${cardId}/creditApplications/${applicationId}`).set({
    applicationId, commandId: `apply-${suffix}`, cardId, creditId, sourceInvoiceId,
    destinationInvoiceId: targetInvoiceId, destinationRevision: 1, amountCents: appliedCents,
    immutable: true, createdAt: '2026-11-20T00:00:00.000Z'});
  return {owner, cardId, sourceInvoiceId, targetInvoiceId, transactionId, creditId, applicationId};
}

const amendment = (f, amountCents, revision, commandId) => ({cardId: f.cardId,
  invoiceId: f.sourceInvoiceId, transactionId: f.transactionId, transactionWalletId: 'principal',
  newAmountCents: amountCents, expectedRevision: revision, commandId,
  reason: 'Entitlement corrigido', metadata: {}});

test('invalidates unused entitlement without creating recovery or financial side effects', async () => {
  const f = await fixture({appliedCents: 0, targetStatus: 'open'});
  const result = await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendment(f, 100000, 3, `unused-${f.cardId}`));
  assert.equal(result.status, 200, JSON.stringify(result.body));
  assert.equal(result.body.result.invalidations[0].amountCents, 20000);
  assert.equal(result.body.result.recoveries.length, 0);
  const history = await call('getCreditCardCreditHistory', f.owner.idToken, {cardId: f.cardId});
  assert.equal(history.body.result.availableAmountCents, 0);
  assert.equal(history.body.result.credits[0].entitlementCents, 0);
  const reconciliations = await db.collection('settlementReconciliations')
    .where('transactionId', '==', f.transactionId).get();
  assert.equal(reconciliations.size, 0);
  assert.equal((await db.doc(`users/${f.owner.uid}/wallets/principal`).get()).data().balance, 5000);
});

test('creates one recovery for active consumption and recalculates open beneficiary invoice', async () => {
  const f = await fixture({targetStatus: 'open'});
  const data = amendment(f, 100000, 3, `partial-${f.cardId}`);
  const first = await call('amendReopenedCreditCardPurchase', f.owner.idToken, data);
  const retry = await call('amendReopenedCreditCardPurchase', f.owner.idToken, data);
  assert.equal(first.status, 200, JSON.stringify(first.body));
  assert.equal(retry.status, 200, JSON.stringify(retry.body));
  assert.equal(retry.body.result.idempotent, true);
  assert.equal(first.body.result.recoveries[0].dueCents, 15000);
  const beneficiary = (await db.doc(`creditCards/${f.cardId}/invoices/${f.targetInvoiceId}`).get()).data();
  assert.equal(beneficiary.residualAmountCents, 15000);
  assert.deepEqual(beneficiary.memberShares, {preserved: 15000});
  assert.equal((await db.collection(`creditCards/${f.cardId}/creditRecoveries`).get()).size, 1);
});

test('partial recovery payment, reversal, cancellation and restricted compensation stay append-only', async () => {
  const f = await fixture({targetStatus: 'paid', cardState: 'closed'});
  const amend = await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendment(f, 100000, 3, `paid-target-${f.cardId}`));
  assert.equal(amend.status, 200, JSON.stringify(amend.body));
  const recovery = amend.body.result.recoveries[0];
  const payData = {cardId: f.cardId, recoveryId: recovery.recoveryId,
    amountCents: 6000, expectedRevision: 1, commandId: `pay-${f.cardId}`};
  const payment = await call('payCardCreditRecovery', f.owner.idToken, payData);
  const paymentRetry = await call('payCardCreditRecovery', f.owner.idToken, payData);
  assert.equal(payment.status, 200, JSON.stringify(payment.body));
  assert.equal(paymentRetry.body.result.idempotent, true);
  assert.equal(payment.body.result.recovery.pendingCents, 9000);
  const reverseData = {cardId: f.cardId, applicationId: f.applicationId,
    amountCents: 15000, reason: 'Aplicação desfeita', expectedRevision: 2,
    commandId: `reverse-${f.cardId}`};
  const reversed = await call('reverseCardCreditApplication', f.owner.idToken, reverseData);
  const retry = await call('reverseCardCreditApplication', f.owner.idToken, reverseData);
  assert.equal(reversed.status, 200, JSON.stringify(reversed.body));
  assert.equal(retry.body.result.idempotent, true);
  assert.equal(reversed.body.result.cancellations[0].amountCents, 9000);
  assert.equal(reversed.body.result.compensations[0].amountCents, 6000);
  const history = await call('getCreditCardCreditHistory', f.owner.idToken, {cardId: f.cardId});
  assert.equal(history.body.result.availableAmountCents, 0);
  assert.equal(history.body.result.restrictedCompensationCents, 6000);
  assert.equal(history.body.result.credits[0].activeApplicationCents, 0);
  assert.equal(history.body.result.applications[0].activeAmountCents, 0);
  assert.equal(history.body.result.applications[0].reversedCents, 15000);
  assert.equal(history.body.result.recoveries[0].pendingCents, 0);
  assert.equal((await db.doc(`users/${f.owner.uid}/wallets/principal`).get()).data().balance, 5000);
});

test('keeps multiple recovery causes isolated and rejects stale concurrent commands', async () => {
  const f = await fixture();
  const first = await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendment(f, 90000, 3, `cause-a-${f.cardId}`));
  assert.equal(first.status, 200, JSON.stringify(first.body));
  assert.equal(first.body.result.recoveries[0].dueCents, 5000);
  const second = await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendment(f, 100000, 4, `cause-b-${f.cardId}`));
  assert.equal(second.status, 200, JSON.stringify(second.body));
  assert.equal(second.body.result.recoveries[0].dueCents, 10000);
  assert.notEqual(first.body.result.recoveries[0].recoveryId,
    second.body.result.recoveries[0].recoveryId);
  const recoveries = await db.collection(`creditCards/${f.cardId}/creditRecoveries`).get();
  assert.equal(recoveries.size, 2);
  const [left, right] = await Promise.all(recoveries.docs.map((doc, index) =>
    call('payCardCreditRecovery', f.owner.idToken, {cardId: f.cardId, recoveryId: doc.id,
      amountCents: 1000, expectedRevision: 2, commandId: `race-${index}-${f.cardId}`})));
  assert.equal([left.status, right.status].filter((status) => status === 200).length, 1);
  // The Firestore race may be won by either request. Replay the command
  // that actually committed, not the first document in query order.
  const winner = left.status === 200 ? 0 : 1;
  const conflict = await call('payCardCreditRecovery', f.owner.idToken, {
    cardId: f.cardId, recoveryId: recoveries.docs[winner].id, amountCents: 2000,
    expectedRevision: 3, commandId: `race-${winner}-${f.cardId}`});
  assert.notEqual(conflict.status, 200);
});
