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

async function user(prefix = 'invoice') {
  sequence += 1;
  const email = `${prefix}-${Date.now()}-${sequence}@example.test`;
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
    method: 'POST',
    headers: {'content-type': 'application/json', authorization: `Bearer ${idToken}`},
    body: JSON.stringify({data}),
  });
  return {status: response.status, body: await response.json()};
}
async function callUnauthenticated(name, data) {
  const response = await fetch(`http://127.0.0.1:5001/${projectId}/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json'}, body: JSON.stringify({data}),
  });
  return response.status;
}

async function fixture({amountCents = 100000, withLegacyOperation = true, shared = false} = {}) {
  const owner = await user('owner');
  const other = await user('other');
  const suffix = `${Date.now()}-${sequence}`;
  const cardId = `card-${suffix}`;
  const invoiceId = '2026-11';
  const transactionId = `purchase-${suffix}`;
  const transactionWalletId = shared ? `shared-${suffix}` : 'principal';
  if (shared) await db.doc(`wallets/${transactionWalletId}`).set({
    type: 'shared', ownerId: owner.uid, memberIds: [owner.uid, other.uid],
  });
  if (shared) await db.doc(`creditCardAccess/${other.uid}/cards/${cardId}`).set({
    authorizedUid: other.uid, cardId, ownerMemberId: owner.uid,
    householdWalletId: transactionWalletId, status: 'active',
  });
  await db.doc(`users/${owner.uid}/wallets/principal`).set({
    ownerId: owner.uid, type: 'individual', balance: 5000,
  });
  await db.doc(`creditCards/${cardId}`).set({
    id: cardId, ownerMemberId: owner.uid, modality: 'credit', isActive: true,
    ...(shared ? {sharedWithHousehold: true, householdWalletId: transactionWalletId} : {}),
    usedLimit: 0, closingDay: 20, dueDay: 10,
  });
  await db.doc(`creditCards/${cardId}/invoices/${invoiceId}`).set({
    id: invoiceId, cardId, ownerMemberId: owner.uid, referenceYear: 2026,
    referenceMonth: 11, total: amountCents / 100, initialBalance: 0,
    status: 'paid', paidAt: '2026-11-10T10:00:00.000Z',
    paymentWalletId: 'principal', createdAt: '2026-11-01T00:00:00.000Z',
    updatedAt: '2026-11-10T10:00:00.000Z',
  });
  await db.doc(`creditCards/${cardId}/charges/${transactionId}`).set({
    transactionId, invoiceId, amount: amountCents / 100, amountCents,
    createdAt: '2026-11-01T00:00:00.000Z',
  });
  await db.doc(shared ? `wallets/${transactionWalletId}/transactions/${transactionId}` :
    `users/${owner.uid}/transactions/${transactionId}`).set({
    id: transactionId, walletId: transactionWalletId, type: 'expense',
    value: amountCents / 100, paymentMethod: 'creditCard',
    paymentSourceId: cardId, paidByMemberId: owner.uid,
    financialStatus: 'invoice', isSettledByInvoice: true,
    memberShares: shared ? {[owner.uid]: amountCents / 250, [other.uid]: amountCents * 3 / 500} : {},
    responsibilityStatus: shared ? 'defined' : null, financialRevision: 0,
    date: '2026-11-01T12:00:00.000Z', description: 'Compra', category: 'Outros',
  });
  if (withLegacyOperation) {
    await db.doc(`financialOperations/${cardId}:${invoiceId}:invoice-payment:v1`).set({
      operationId: `${cardId}:${invoiceId}:invoice-payment:v1`, cardId, invoiceId,
      operationType: 'creditCardInvoicePayment', sourceId: 'principal',
      amount: amountCents / 100, amountCents, state: 'applied',
      actorUserId: owner.uid, appliedAt: '2026-11-10T10:00:00.000Z',
      createdAt: '2026-11-10T10:00:00.000Z',
    });
  }
  return {owner, other, cardId, invoiceId, transactionId, transactionWalletId};
}

const reopenData = (f, overrides = {}) => ({
  cardId: f.cardId, invoiceId: f.invoiceId, commandId: `reopen-${f.cardId}`,
  expectedRevision: 0, reason: 'Compra lançada com valor incorreto', confirmed: true,
  ...overrides,
});

const amendData = (f, revision, amountCents, commandId) => ({
  cardId: f.cardId, invoiceId: f.invoiceId, transactionId: f.transactionId,
  transactionWalletId: f.transactionWalletId, commandId, expectedRevision: revision,
  newAmountCents: amountCents, reason: 'Correção conferida',
  metadata: {description: 'Compra corrigida', category: 'Outros'},
});

test('owner reopens with reason, preserves legacy payment, and retry is idempotent', async () => {
  const f = await fixture();
  const first = await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f));
  const retry = await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f));
  assert.equal(first.status, 200, JSON.stringify(first.body));
  assert.equal(retry.status, 200, JSON.stringify(retry.body));
  assert.equal(first.body.result.invoice.status, 'reopened');
  assert.equal(first.body.result.invoice.paymentsAppliedCents, 100000);
  assert.equal(retry.body.result.idempotent, true);
  const payments = await db.collection(`creditCards/${f.cardId}/invoices/${f.invoiceId}/payments`).get();
  assert.equal(payments.size, 1);
  assert.equal(payments.docs[0].data().amountAppliedCents, 100000);
  const history = await call('getCreditCardInvoiceHistory', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId,
  });
  assert.equal(history.status, 200, JSON.stringify(history.body));
  assert.equal(history.body.result.payments.length, 1);
  assert.ok(history.body.result.operations.some((item) => item.operationType === 'invoiceReopened'));
  const reopens = await db.collection('financialOperations')
    .where('operationType', '==', 'invoiceReopened').get();
  assert.equal(reopens.docs.filter((doc) => doc.data().cardId === f.cardId).length, 1);
});

test('reopening rejects non-owner, missing reason, missing confirmation, and divergent replay', async () => {
  const f = await fixture();
  assert.notEqual((await call('reopenCreditCardInvoice', f.other.idToken, reopenData(f))).status, 200);
  assert.notEqual((await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f, {reason: ' '}))).status, 200);
  assert.notEqual((await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f, {confirmed: false}))).status, 200);
  assert.equal((await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f))).status, 200);
  const conflict = await call('reopenCreditCardInvoice', f.owner.idToken,
    reopenData(f, {reason: 'Payload diferente'}));
  assert.notEqual(conflict.status, 200);
  assert.equal((await db.doc(`creditCards/${f.cardId}/invoices/${f.invoiceId}`).get()).data().invoiceRevision, 1);
});

test('correction requires explicit reopening and historical payment evidence', async () => {
  const f = await fixture();
  const blocked = await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendData(f, 0, 80000, `blocked-${f.cardId}`));
  assert.notEqual(blocked.status, 200);
  assert.equal((await db.doc(`creditCards/${f.cardId}/charges/${f.transactionId}`).get()).data().amountCents, 100000);
  const legacyWithoutEvidence = await fixture({withLegacyOperation: false});
  const unsafe = await call('reopenCreditCardInvoice', legacyWithoutEvidence.owner.idToken,
    reopenData(legacyWithoutEvidence));
  assert.notEqual(unsafe.status, 200);
  assert.equal((await db.collection(`creditCards/${legacyWithoutEvidence.cardId}/invoices/${legacyWithoutEvidence.invoiceId}/payments`).get()).size, 0);
});

test('smaller correction creates card credit and preserves payment and charge history', async () => {
  const f = await fixture();
  assert.equal((await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f))).status, 200);
  const amendment = await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendData(f, 1, 80000, `smaller-${f.cardId}`));
  assert.equal(amendment.status, 200, JSON.stringify(amendment.body));
  const closed = await call('closeCreditCardInvoice', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId, commandId: `close-${f.cardId}`, expectedRevision: 2,
  });
  assert.equal(closed.status, 200, JSON.stringify(closed.body));
  assert.equal(closed.body.result.invoice.status, 'paid');
  assert.equal(closed.body.result.invoice.creditAmountCents, 20000);
  assert.equal(closed.body.result.credit.availableAmountCents, 20000);
  const charge = (await db.doc(`creditCards/${f.cardId}/charges/${f.transactionId}`).get()).data();
  assert.equal(charge.originalAmountCents, 100000);
  assert.equal(charge.currentAmountCents, 80000);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices/${f.invoiceId}/payments`).get()).size, 1);
  assert.equal((await db.collection(`creditCards/${f.cardId}/credits`).get()).size, 1);
  assert.equal((await db.doc(`users/${f.owner.uid}/wallets/principal`).get()).data().balance, 5000);
});

test('larger correction supports partial and complementary payments without duplication', async () => {
  const f = await fixture();
  assert.equal((await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f))).status, 200);
  assert.equal((await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendData(f, 1, 120000, `larger-${f.cardId}`))).status, 200);
  assert.equal((await call('closeCreditCardInvoice', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId, commandId: `close-${f.cardId}`, expectedRevision: 2,
  })).status, 200);
  const partialData = {cardId: f.cardId, invoiceId: f.invoiceId, walletId: 'principal',
    commandId: `partial-${f.cardId}`, expectedRevision: 3, amountCents: 5000};
  const partial = await call('payCreditCardInvoice', f.owner.idToken, partialData);
  const retry = await call('payCreditCardInvoice', f.owner.idToken, partialData);
  assert.equal(partial.status, 200, JSON.stringify(partial.body));
  assert.equal(retry.body.result.idempotent, true);
  assert.equal(partial.body.result.invoice.residualAmountCents, 15000);
  const complement = await call('payCreditCardInvoice', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId, walletId: 'principal',
    commandId: `complement-${f.cardId}`, expectedRevision: 4, amountCents: 15000,
  });
  assert.equal(complement.status, 200, JSON.stringify(complement.body));
  assert.equal(complement.body.result.invoice.status, 'paid');
  assert.equal(complement.body.result.invoice.residualAmountCents, 0);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices/${f.invoiceId}/payments`).get()).size, 3);
  assert.equal((await db.doc(`users/${f.owner.uid}/wallets/principal`).get()).data().balance, 4800);
  assert.equal((await db.doc(`creditCards/${f.cardId}`).get()).data().usedLimit, 0);
});

test('unchanged invoice closes with zero residual and no new debit or credit', async () => {
  const f = await fixture();
  assert.equal((await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f))).status, 200);
  const close = await call('closeCreditCardInvoice', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId, commandId: `zero-${f.cardId}`, expectedRevision: 1,
  });
  assert.equal(close.status, 200, JSON.stringify(close.body));
  assert.equal(close.body.result.invoice.residualAmountCents, 0);
  assert.equal(close.body.result.invoice.creditAmountCents, 0);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices/${f.invoiceId}/payments`).get()).size, 1);
  assert.equal((await db.doc(`users/${f.owner.uid}/wallets/principal`).get()).data().balance, 5000);
});

test('sequential corrections preserve revisions and stale or concurrent commands cannot both apply', async () => {
  const f = await fixture();
  assert.equal((await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f))).status, 200);
  assert.equal((await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendData(f, 1, 110000, `sequence-a-${f.cardId}`))).status, 200);
  assert.equal((await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendData(f, 2, 120000, `sequence-b-${f.cardId}`))).status, 200);
  const stale = await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendData(f, 2, 130000, `stale-${f.cardId}`));
  assert.notEqual(stale.status, 200);
  const events = await db.collection('financialOperations')
    .where('invoiceId', '==', f.invoiceId).get();
  assert.equal(events.docs.filter((doc) => doc.data().cardId === f.cardId &&
    doc.data().operationType === 'invoicePurchaseAmended').length, 2);

  const concurrent = await fixture();
  assert.equal((await call('reopenCreditCardInvoice', concurrent.owner.idToken, reopenData(concurrent))).status, 200);
  const [left, right] = await Promise.all([
    call('amendReopenedCreditCardPurchase', concurrent.owner.idToken,
      amendData(concurrent, 1, 90000, `race-a-${concurrent.cardId}`)),
    call('amendReopenedCreditCardPurchase', concurrent.owner.idToken,
      amendData(concurrent, 1, 110000, `race-b-${concurrent.cardId}`)),
  ]);
  assert.equal([left.status, right.status].filter((status) => status === 200).length, 1);
  assert.equal((await db.doc(`creditCards/${concurrent.cardId}/invoices/${concurrent.invoiceId}`).get()).data().invoiceRevision, 2);
});

test('failed payment is atomic and can be safely retried without a partial debit', async () => {
  const f = await fixture();
  assert.equal((await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f))).status, 200);
  assert.equal((await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    amendData(f, 1, 120000, `failure-amend-${f.cardId}`))).status, 200);
  assert.equal((await call('closeCreditCardInvoice', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId, commandId: `failure-close-${f.cardId}`, expectedRevision: 2,
  })).status, 200);
  const commandId = `failure-pay-${f.cardId}`;
  const failed = await call('payCreditCardInvoice', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId, walletId: 'missing-wallet',
    commandId, expectedRevision: 3, amountCents: 20000,
  });
  assert.notEqual(failed.status, 200);
  assert.equal((await db.doc(`users/${f.owner.uid}/wallets/principal`).get()).data().balance, 5000);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices/${f.invoiceId}/payments`).get()).size, 1);
  const recovered = await call('payCreditCardInvoice', f.owner.idToken, {
    cardId: f.cardId, invoiceId: f.invoiceId, walletId: 'principal',
    commandId, expectedRevision: 3, amountCents: 20000,
  });
  assert.equal(recovered.status, 200, JSON.stringify(recovered.body));
  assert.equal((await db.doc(`users/${f.owner.uid}/wallets/principal`).get()).data().balance, 4800);
});

test('shared invoice correction reconciles only the latest revision and preserves paid history', async () => {
  const f = await fixture({shared: true});
  const contextData = {cardId: f.cardId, transactionId: f.transactionId,
    transactionWalletId: f.transactionWalletId};
  assert.notEqual((await call('getInvoicePurchaseCorrectionContext', f.owner.idToken,
    contextData)).status, 200);
  const reopen = await call('reopenCreditCardInvoice', f.owner.idToken, reopenData(f));
  assert.equal(reopen.status, 200, JSON.stringify(reopen.body));
  const context = await call('getInvoicePurchaseCorrectionContext', f.owner.idToken,
    contextData);
  assert.equal(context.status, 200, JSON.stringify(context.body));
  assert.deepEqual(context.body.result, {invoiceId: f.invoiceId, expectedRevision: 1});
  assert.notEqual((await call('getInvoicePurchaseCorrectionContext', f.other.idToken,
    contextData)).status, 200);
  assert.notEqual(await callUnauthenticated('getInvoicePurchaseCorrectionContext',
    contextData), 200);
  const firstPayload = {...amendData(f, 1, 80000, `shared-amend-a-${f.cardId}`),
    memberShares: {[f.owner.uid]: 32000, [f.other.uid]: 48000}};
  assert.notEqual(await callUnauthenticated('amendReopenedCreditCardPurchase', firstPayload), 200);
  assert.notEqual((await call('amendReopenedCreditCardPurchase', f.other.idToken, firstPayload)).status, 200);
  assert.equal((await db.doc(`creditCards/${f.cardId}/invoices/${f.invoiceId}`).get()).data().invoiceRevision, 1);
  const first = await call('amendReopenedCreditCardPurchase', f.owner.idToken, firstPayload);
  assert.equal(first.status, 200, JSON.stringify(first.body));
  assert.equal(first.body.result.reconciliationStatus, 'pending');
  const secondPayload = {...amendData(f, 2, 90000, `shared-amend-b-${f.cardId}`),
    memberShares: {[f.owner.uid]: 36000, [f.other.uid]: 54000}};
  const second = await call('amendReopenedCreditCardPurchase', f.owner.idToken, secondPayload);
  assert.equal(second.status, 200, JSON.stringify(second.body));
  assert.equal(second.body.result.reconciliationStatus, 'pending');
  const stale = await call('reconcileSettlementAmendment', f.owner.idToken,
    {reconciliationId: first.body.result.reconciliationId});
  assert.equal(stale.status, 200, JSON.stringify(stale.body));
  assert.equal(stale.body.result.reconciliation.status, 'superseded');
  const applied = await call('reconcileSettlementAmendment', f.owner.idToken,
    {reconciliationId: second.body.result.reconciliationId});
  assert.equal(applied.status, 200, JSON.stringify(applied.body));
  assert.equal(applied.body.result.reconciliation.status, 'applied');
  const replay = await call('amendReopenedCreditCardPurchase', f.owner.idToken, secondPayload);
  assert.equal(replay.status, 200, JSON.stringify(replay.body));
  assert.equal(replay.body.result.idempotent, true);
  assert.notEqual((await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    {...secondPayload, expectedRevision: 99})).status, 200);
  // A current card member cannot reuse the owner's command identity to read
  // the complete correction result, even with the exact payload.
  assert.notEqual((await call('amendReopenedCreditCardPurchase', f.other.idToken,
    secondPayload)).status, 200);
  assert.notEqual((await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    {...secondPayload, newAmountCents: 91000})).status, 200);
  const invoice = (await db.doc(`creditCards/${f.cardId}/invoices/${f.invoiceId}`).get()).data();
  assert.equal(invoice.invoiceRevision, 3);
  assert.equal(invoice.obligationAmountCents, 90000);
  assert.equal(invoice.paymentsAppliedCents, 100000);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices/${f.invoiceId}/payments`).get()).size, 1);
  assert.equal((await db.collection(`creditCards/${f.cardId}/charges`).get()).size, 1);
  const transaction = (await db.doc(`wallets/${f.transactionWalletId}/transactions/${f.transactionId}`).get()).data();
  assert.equal(transaction.financialRevision, 2);
  assert.equal(transaction.value, 900);
  assert.deepEqual(transaction.memberShares, {[f.owner.uid]: 360, [f.other.uid]: 540});
  const settlements = await db.collection(`wallets/${f.transactionWalletId}/settlements`).get();
  assert.equal(settlements.size, 1);
  assert.equal(settlements.docs[0].data().amountCents, 54000);
  await db.doc(`wallets/${f.transactionWalletId}`).update({memberIds: [f.owner.uid]});
  assert.notEqual((await call('amendReopenedCreditCardPurchase', f.other.idToken, secondPayload)).status, 200);
  assert.equal((await db.doc(`creditCards/${f.cardId}/invoices/${f.invoiceId}`).get()).data().invoiceRevision, 3);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices/${f.invoiceId}/payments`).get()).size, 1);
});

// Each denial gets a new synthetic card/wallet. Compare the persisted financial
// graph, not just the callable's HTTP status.
async function correctionFinancialState(f) {
  const paths = [
    `users/${f.owner.uid}/wallets/principal`,
    `wallets/${f.transactionWalletId}`,
    `wallets/${f.transactionWalletId}/transactions/${f.transactionId}`,
    `creditCards/${f.cardId}`,
    `creditCards/${f.cardId}/invoices/${f.invoiceId}`,
    `creditCards/${f.cardId}/charges/${f.transactionId}`,
  ];
  const documents = await Promise.all(paths.map(async (path) => {
    const snap = await db.doc(path).get();
    return [path, snap.exists ? snap.data() : null];
  }));
  const collections = [
    `creditCards/${f.cardId}/invoices/${f.invoiceId}/payments`,
    `wallets/${f.transactionWalletId}/settlements`,
    `wallets/${f.transactionWalletId}/settlementSupersessions`,
  ];
  const entries = await Promise.all(collections.map(async (path) => {
    const snap = await db.collection(path).get();
    return [path, snap.docs.map((doc) => [doc.id, doc.data()])];
  }));
  const operation = await db.collection('financialOperations').where('cardId', '==', f.cardId).get();
  const reconciliations = await db.collection('settlementReconciliations')
    .where('walletId', '==', f.transactionWalletId).get();
  const commands = await db.collection('financialCommands')
    .where('transactionId', '==', `invoice:${f.cardId}:${f.invoiceId}`).get();
  const reconciliationOperations = await db.collection('financialOperations')
    .where('reconciliationId', '==',
      `${f.transactionWalletId}:${f.transactionId}:1`).get();
  return JSON.parse(JSON.stringify({documents, entries,
    operations: operation.docs.map((doc) => [doc.id, doc.data()]),
    commands: commands.docs.map((doc) => [doc.id, doc.data()]),
    reconciliationOperations: reconciliationOperations.docs.map((doc) => [doc.id, doc.data()]),
    reconciliations: reconciliations.docs.map((doc) => [doc.id, doc.data()])}));
}

const deniedCorrectionScenarios = [
  ['unauthenticated', async (f, payload) =>
    ({status: await callUnauthenticated('amendReopenedCreditCardPurchase', payload)})],
  ['external user', async (f, payload) =>
    call('amendReopenedCreditCardPurchase', (await user('external')).idToken, payload)],
  ['different actor replay', async (f, payload) =>
    call('amendReopenedCreditCardPurchase', f.other.idToken, payload)],
  ['different wallet', async (f, payload) =>
    call('amendReopenedCreditCardPurchase', f.owner.idToken,
      {...payload, transactionWalletId: 'other-wallet'})],
  ['divergent amount', async (f, payload) =>
    call('amendReopenedCreditCardPurchase', f.owner.idToken,
      {...payload, newAmountCents: 81000})],
  ['divergent revision', async (f, payload) =>
    call('amendReopenedCreditCardPurchase', f.owner.idToken,
      {...payload, expectedRevision: 99})],
  ['invalid participant', async (f, payload) =>
    call('amendReopenedCreditCardPurchase', f.owner.idToken,
      {...payload, memberShares: {[f.owner.uid]: 32000, 'not-a-member': 48000}})],
  ['invalid purchase', async (f, payload) =>
    call('amendReopenedCreditCardPurchase', f.owner.idToken,
      {...payload, transactionId: 'not-the-purchase'})],
  ['invalid invoice', async (f, payload) =>
    call('amendReopenedCreditCardPurchase', f.owner.idToken,
      {...payload, invoiceId: 'not-the-invoice'})],
  ['failure before commit', async (f, payload) =>
    call('amendReopenedCreditCardPurchase', f.owner.idToken,
      {...payload, reason: ' '})],
];

for (const [scenario, attempt] of deniedCorrectionScenarios) {
  test(`shared invoice correction rejects ${scenario} without financial effects`, async () => {
    const f = await fixture({shared: true});
    assert.equal((await call('reopenCreditCardInvoice', f.owner.idToken,
      reopenData(f))).status, 200);
    const payload = {...amendData(f, 1, 80000, `negative-${scenario}-${f.cardId}`),
      memberShares: {[f.owner.uid]: 32000, [f.other.uid]: 48000}};
    const before = await correctionFinancialState(f);
    const result = await attempt(f, payload);
    assert.notEqual(result.status, 200, scenario);
    assert.deepEqual(await correctionFinancialState(f), before, scenario);
  });
}

test('removed shared member cannot replay or change a correction', async () => {
  const f = await fixture({shared: true});
  assert.equal((await call('reopenCreditCardInvoice', f.owner.idToken,
    reopenData(f))).status, 200);
  await db.doc(`wallets/${f.transactionWalletId}`).update({memberIds: [f.owner.uid]});
  const payload = {...amendData(f, 1, 80000, `removed-${f.cardId}`),
    memberShares: {[f.owner.uid]: 32000, [f.other.uid]: 48000}};
  const before = await correctionFinancialState(f);
  assert.notEqual((await call('amendReopenedCreditCardPurchase', f.other.idToken,
    payload)).status, 200);
  assert.deepEqual(await correctionFinancialState(f), before);
});

test('lost correction response replays once without changing the committed graph', async () => {
  const f = await fixture({shared: true});
  assert.equal((await call('reopenCreditCardInvoice', f.owner.idToken,
    reopenData(f))).status, 200);
  const payload = {...amendData(f, 1, 80000, `lost-${f.cardId}`),
    memberShares: {[f.owner.uid]: 32000, [f.other.uid]: 48000}};
  // The first HTTP response is intentionally not consumed by the client.
  assert.equal((await call('amendReopenedCreditCardPurchase', f.owner.idToken,
    payload)).status, 200);
  const committed = await correctionFinancialState(f);
  const replay = await call('amendReopenedCreditCardPurchase', f.owner.idToken, payload);
  assert.equal(replay.status, 200, JSON.stringify(replay.body));
  assert.equal(replay.body.result.idempotent, true);
  assert.deepEqual(await correctionFinancialState(f), committed);
});

test('reconciliation failure after correction commit preserves pending graph and retries once', async () => {
  const f = await fixture({shared: true});
  assert.equal((await call('reopenCreditCardInvoice', f.owner.idToken,
    reopenData(f))).status, 200);
  const payload = {...amendData(f, 1, 80000, `reconcile-failure-${f.cardId}`),
    memberShares: {[f.owner.uid]: 32000, [f.other.uid]: 48000}};
  const amendment = await call('amendReopenedCreditCardPurchase', f.owner.idToken, payload);
  assert.equal(amendment.status, 200, JSON.stringify(amendment.body));
  const reconciliationId = amendment.body.result.reconciliationId;
  const committed = await correctionFinancialState(f);
  await db.doc(`personalFinancialResets/${f.other.uid}`).set({status: 'running'});
  try {
    const blocked = await call('reconcileSettlementAmendment', f.owner.idToken,
      {reconciliationId});
    assert.notEqual(blocked.status, 200);
    assert.deepEqual(await correctionFinancialState(f), committed);
  } finally {
    await db.doc(`personalFinancialResets/${f.other.uid}`).delete();
  }
  const applied = await call('reconcileSettlementAmendment', f.owner.idToken,
    {reconciliationId});
  assert.equal(applied.status, 200, JSON.stringify(applied.body));
  assert.equal(applied.body.result.reconciliation.status, 'applied');
  const recovered = await correctionFinancialState(f);
  assert.equal((await db.doc(`creditCards/${f.cardId}/invoices/${f.invoiceId}`).get())
    .data().invoiceRevision, 2);
  const repeat = await call('reconcileSettlementAmendment', f.owner.idToken,
    {reconciliationId});
  assert.equal(repeat.status, 200);
  assert.equal(repeat.body.result.idempotent, true);
  assert.deepEqual(await correctionFinancialState(f), recovered);
});
