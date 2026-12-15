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
  const email = `credit-${Date.now()}-${sequence}@example.test`;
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

async function call(name, idToken, data) {
  const response = await fetch(`http://127.0.0.1:5001/${projectId}/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${idToken}`},
    body: JSON.stringify({data}),
  });
  return {status: response.status, body: await response.json()};
}

async function fixture() {
  const owner = await user();
  const suffix = `${Date.now()}-${sequence}`;
  const cardId = `credit-card-${suffix}`;
  const invoiceId = '2026-10';
  const transactionId = `purchase-${suffix}`;
  await db.doc(`users/${owner.uid}/wallets/principal`).set({ownerId: owner.uid, type: 'individual', balance: 5000});
  await db.doc(`creditCards/${cardId}`).set({id: cardId, ownerMemberId: owner.uid,
    modality: 'credit', isActive: true, usedLimit: 0, closingDay: 20, dueDay: 10});
  await db.doc(`creditCards/${cardId}/invoices/${invoiceId}`).set({id: invoiceId, cardId,
    ownerMemberId: owner.uid, total: 1000, obligationAmountCents: 100000,
    paymentsAppliedCents: 100000, residualAmountCents: 0, invoiceRevision: 0,
    status: 'paid', lastPaymentId: 'payment-original', createdAt: '2026-10-01T00:00:00.000Z'});
  await db.doc(`creditCards/${cardId}/invoices/${invoiceId}/payments/payment-original`).set({
    paymentId: 'payment-original', cardId, invoiceId, amountCents: 100000,
    amountAppliedCents: 100000, immutable: true, createdAt: '2026-10-10T00:00:00.000Z'});
  await db.doc(`creditCards/${cardId}/charges/${transactionId}`).set({transactionId, invoiceId,
    amount: 1000, amountCents: 100000, memberShares: {owner: 1000}, createdAt: '2026-10-01T00:00:00.000Z'});
  await db.doc(`users/${owner.uid}/transactions/${transactionId}`).set({id: transactionId,
    walletId: 'principal', type: 'expense', value: 1000, paymentMethod: 'creditCard',
    paymentSourceId: cardId, paidByMemberId: owner.uid, financialStatus: 'invoice',
    isSettledByInvoice: true, memberShares: {}, responsibilityStatus: null, financialRevision: 0});
  return {owner, cardId, invoiceId, transactionId};
}

async function amendAndClose(f, amountCents, expectedRevision, suffix) {
  const amend = await call('amendReopenedCreditCardPurchase', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId, transactionId: f.transactionId,
    transactionWalletId: 'principal', commandId: `amend-${suffix}-${f.cardId}`,
    expectedRevision, newAmountCents: amountCents, reason: 'Correção validada', metadata: {},
  });
  assert.equal(amend.status, 200, JSON.stringify(amend.body));
  const close = await call('closeCreditCardInvoice', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId, commandId: `close-${suffix}-${f.cardId}`,
    expectedRevision: expectedRevision + 1,
  });
  assert.equal(close.status, 200, JSON.stringify(close.body));
  return close;
}

async function reopen(f, expectedRevision, suffix) {
  const result = await call('reopenCreditCardInvoice', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId, commandId: `reopen-${suffix}-${f.cardId}`,
    expectedRevision, reason: 'Nova correção identificada', confirmed: true,
  });
  assert.equal(result.status, 200, JSON.stringify(result.body));
  return result;
}

async function futureInvoice(f, invoiceId, amountCents) {
  await db.doc(`creditCards/${f.cardId}/invoices/${invoiceId}`).set({id: invoiceId,
    cardId: f.cardId, ownerMemberId: f.owner.uid, total: amountCents / 100,
    obligationAmountCents: amountCents, paymentsAppliedCents: 0, residualAmountCents: amountCents,
    invoiceRevision: 0, status: 'open', memberShares: {preserved: amountCents},
    createdAt: `${invoiceId}-01T00:00:00.000Z`});
}

test('creates normal and complementary immutable credits and preserves the original', async () => {
  const f = await fixture();
  await reopen(f, 0, 'first');
  const first = await amendAndClose(f, 80000, 1, 'first');
  assert.equal(first.body.result.credit.originalAmountCents, 20000);
  assert.equal(first.body.result.credit.creditKind, 'normal');
  await reopen(f, 3, 'second');
  const second = await amendAndClose(f, 74000, 4, 'second');
  assert.equal(second.body.result.credit.originalAmountCents, 6000);
  assert.equal(second.body.result.credit.creditKind, 'complementary');
  const history = await call('getCreditCardCreditHistory', f.owner.idToken, {cardId: f.cardId});
  assert.equal(history.status, 200, JSON.stringify(history.body));
  assert.deepEqual(history.body.result.credits.map((credit) => credit.originalAmountCents), [20000, 6000]);
  assert.equal(history.body.result.availableAmountCents, 26000);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices/${f.invoiceId}/payments`).get()).size, 1);
});

test('consumes distinct credits FIFO, partially, without charges, payments, shares, or settlements', async () => {
  const f = await fixture();
  await reopen(f, 0, 'first');
  await amendAndClose(f, 80000, 1, 'first');
  await reopen(f, 3, 'second');
  await amendAndClose(f, 74000, 4, 'second');
  await futureInvoice(f, '2026-11', 25000);
  const beforeCharges = (await db.collection(`creditCards/${f.cardId}/charges`).get()).size;
  const beforeSettlements = (await db.collection('settlementReconciliations').get()).size;
  const data = {cardId: f.cardId, invoiceId: '2026-11', commandId: `fifo-${f.cardId}`, expectedRevision: 0};
  const first = await call('closeCreditCardInvoice', f.owner.idToken, data);
  const retry = await call('closeCreditCardInvoice', f.owner.idToken, data);
  assert.equal(first.status, 200, JSON.stringify(first.body));
  assert.equal(retry.status, 200, JSON.stringify(retry.body));
  assert.equal(retry.body.result.idempotent, true);
  assert.deepEqual(first.body.result.creditApplications.map((item) => item.amountCents), [20000, 5000]);
  assert.equal(first.body.result.invoice.status, 'paid');
  assert.equal(first.body.result.invoice.residualAmountCents, 0);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices/2026-11/payments`).get()).size, 0);
  assert.equal((await db.collection(`creditCards/${f.cardId}/charges`).get()).size, beforeCharges);
  assert.equal((await db.collection('settlementReconciliations').get()).size, beforeSettlements);
  assert.deepEqual((await db.doc(`creditCards/${f.cardId}/invoices/2026-11`).get()).data().memberShares,
    {preserved: 25000});
  const history = await call('getCreditCardCreditHistory', f.owner.idToken, {cardId: f.cardId});
  assert.equal(history.body.result.availableAmountCents, 1000);
  assert.deepEqual(history.body.result.credits.map((credit) => credit.availableAmountCents), [0, 1000]);
});

test('rejects divergent replay and never permits negative credit balance', async () => {
  const f = await fixture();
  await reopen(f, 0, 'first');
  await amendAndClose(f, 80000, 1, 'first');
  await futureInvoice(f, '2026-11', 10000);
  await futureInvoice(f, '2026-12', 10000);
  const data = {cardId: f.cardId, invoiceId: '2026-11', commandId: `conflict-${f.cardId}`, expectedRevision: 0};
  assert.equal((await call('closeCreditCardInvoice', f.owner.idToken, data)).status, 200);
  const conflict = await call('closeCreditCardInvoice', f.owner.idToken,
    {...data, invoiceId: '2026-12'});
  assert.notEqual(conflict.status, 200);
  const history = await call('getCreditCardCreditHistory', f.owner.idToken, {cardId: f.cardId});
  assert.equal(history.body.result.availableAmountCents, 10000);
  assert.ok(history.body.result.credits.every((credit) => credit.availableAmountCents >= 0));
});

test('serializes concurrent invoice closings without double-consuming credit', async () => {
  const f = await fixture();
  await reopen(f, 0, 'first');
  await amendAndClose(f, 80000, 1, 'first');
  await futureInvoice(f, '2026-11', 15000);
  await futureInvoice(f, '2026-12', 15000);
  const [left, right] = await Promise.all([
    call('closeCreditCardInvoice', f.owner.idToken, {cardId: f.cardId, invoiceId: '2026-11',
      commandId: `race-left-${f.cardId}`, expectedRevision: 0}),
    call('closeCreditCardInvoice', f.owner.idToken, {cardId: f.cardId, invoiceId: '2026-12',
      commandId: `race-right-${f.cardId}`, expectedRevision: 0}),
  ]);
  assert.equal(left.status, 200, JSON.stringify(left.body));
  assert.equal(right.status, 200, JSON.stringify(right.body));
  const applications = await db.collection(`creditCards/${f.cardId}/creditApplications`).get();
  assert.equal(applications.docs.reduce((sum, doc) => sum + doc.data().amountCents, 0), 20000);
  const invoices = await Promise.all(['2026-11', '2026-12'].map((id) =>
    db.doc(`creditCards/${f.cardId}/invoices/${id}`).get()));
  assert.equal(invoices.reduce((sum, doc) => sum + doc.data().residualAmountCents, 0), 10000);
});

test('inactive and permanently closed cards preserve credit without automatic transfer', async () => {
  const f = await fixture();
  await reopen(f, 0, 'first');
  await amendAndClose(f, 80000, 1, 'first');
  const walletBefore = (await db.doc(`users/${f.owner.uid}/wallets/principal`).get()).data().balance;
  await db.doc(`creditCards/${f.cardId}`).update({isActive: false, lifecycleStatus: 'closed'});
  const history = await call('getCreditCardCreditHistory', f.owner.idToken, {cardId: f.cardId});
  assert.equal(history.status, 200, JSON.stringify(history.body));
  assert.equal(history.body.result.availableAmountCents, 20000);
  assert.equal((await db.doc(`users/${f.owner.uid}/wallets/principal`).get()).data().balance, walletBefore);
  assert.equal((await db.collection(`creditCards/${f.cardId}/creditApplications`).get()).size, 0);
});
