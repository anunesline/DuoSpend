const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');

if (!admin.apps.length) admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
const auth = admin.auth();
const authBase = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const callableUrl = 'http://127.0.0.1:5001/demo-orbit-security/us-central1/reverseSettledTransaction';
let sequence = 0;

async function createUser() {
  sequence += 1;
  const email = `reversal-${Date.now()}-${sequence}@example.test`;
  const password = 'OrbitTest123!';
  const created = await auth.createUser({email, password, emailVerified: true});
  const response = await fetch(`${authBase}/accounts:signInWithPassword?key=demo`, {
    method: 'POST',
    headers: {'content-type': 'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  const body = await response.json();
  assert.equal(response.ok, true, JSON.stringify(body));
  return {uid: created.uid, idToken: body.idToken};
}

async function call(data, idToken) {
  const response = await fetch(callableUrl, {
    method: 'POST',
    headers: {'content-type': 'application/json', authorization: `Bearer ${idToken}`},
    body: JSON.stringify({data}),
  });
  return {http: response.status, body: await response.json()};
}

test('reverses a settled wallet transaction once and preserves the original record', async () => {
  const user = await createUser();
  const id = `reversal-wallet-${user.uid}`;
  const wallet = db.doc(`users/${user.uid}/wallets/principal`);
  const transaction = db.doc(`users/${user.uid}/transactions/${id}`);
  await wallet.set({ownerId: user.uid, type: 'individual', balance: 900, updatedAt: 'before'});
  await transaction.set({
    id, description: 'Despesa de teste', value: 100, type: 'expense', walletId: 'principal',
    paymentMethod: 'pix', paymentSourceId: 'principal', paidByMemberId: user.uid,
    financialStatus: 'settled', financialSettledAt: '2026-10-20T12:00:00.000Z',
  });
  await db.doc(`financialOperations/${id}:wallet-impact:v1`).set({
    transactionId: id, sourceId: 'principal', amount: 100, direction: 'debit', state: 'applied',
  });

  const first = await call({transactionId: id, transactionWalletId: 'principal'}, user.idToken);
  assert.equal(first.http, 200, JSON.stringify(first));
  assert.equal(first.body.result.transaction.financialStatus, 'reversed');
  assert.ok(first.body.result.transaction.financialReversedAt);
  assert.equal((await wallet.get()).data().balance, 1000);
  assert.equal((await transaction.get()).exists, true);
  assert.equal((await db.doc(`financialOperations/${id}:wallet-impact:v1`).get()).data().state, 'reversed');

  const second = await call({transactionId: id, transactionWalletId: 'principal'}, user.idToken);
  assert.equal(second.http, 200, JSON.stringify(second));
  assert.equal(second.body.result.idempotent, true);
  assert.equal((await wallet.get()).data().balance, 1000);
});

test('reverses a credit-card purchase on an unpaid invoice without changing wallet balance', async () => {
  const user = await createUser();
  const transactionId = `reversal-card-${user.uid}`;
  const cardId = `card-${user.uid}`;
  const card = db.doc(`creditCards/${cardId}`);
  const transaction = db.doc(`users/${user.uid}/transactions/${transactionId}`);
  const invoice = card.collection('invoices').doc('2026-10');
  const charge = card.collection('charges').doc(transactionId);
  await db.doc(`users/${user.uid}/wallets/principal`).set({ownerId: user.uid, type: 'individual', balance: 500});
  await card.set({ownerMemberId: user.uid, modality: 'credit', usedLimit: 80, isActive: true});
  await invoice.set({id: '2026-10', cardId, ownerMemberId: user.uid, total: 80, status: 'open'});
  await charge.set({transactionId, invoiceId: '2026-10', amount: 80});
  await transaction.set({
    id: transactionId, description: 'Compra no crédito', value: 80, type: 'expense',
    walletId: 'principal', paymentMethod: 'creditCard', paymentSourceId: cardId,
    paidByMemberId: user.uid, financialStatus: 'invoice',
  });
  await db.doc(`financialOperations/${cardId}:${transactionId}:card-purchase:v1`).set({
    transactionId, cardId, amount: 80, operationType: 'creditCardPurchase', state: 'applied',
  });

  const result = await call({transactionId, transactionWalletId: 'principal'}, user.idToken);
  assert.equal(result.http, 200, JSON.stringify(result));
  assert.equal((await invoice.get()).data().total, 0);
  assert.equal((await card.get()).data().usedLimit, 0);
  assert.equal((await charge.get()).data().state, 'reversed');
  assert.equal((await db.doc(`users/${user.uid}/wallets/principal`).get()).data().balance, 500);
  assert.equal((await transaction.get()).data().financialStatus, 'reversed');
});

test('refuses a credit-card reversal after the invoice has been paid', async () => {
  const user = await createUser();
  const transactionId = `reversal-paid-${user.uid}`;
  const cardId = `card-paid-${user.uid}`;
  const card = db.doc(`creditCards/${cardId}`);
  const transaction = db.doc(`users/${user.uid}/transactions/${transactionId}`);
  const invoice = card.collection('invoices').doc('2026-10');
  await db.doc(`users/${user.uid}/wallets/principal`).set({ownerId: user.uid, type: 'individual', balance: 420});
  await card.set({ownerMemberId: user.uid, modality: 'credit', usedLimit: 60, isActive: true});
  await invoice.set({id: '2026-10', cardId, ownerMemberId: user.uid, total: 60, status: 'paid', paidAt: '2026-10-24T12:00:00.000Z'});
  await card.collection('charges').doc(transactionId).set({transactionId, invoiceId: '2026-10', amount: 60});
  await transaction.set({
    id: transactionId, value: 60, type: 'expense', walletId: 'principal',
    paymentMethod: 'creditCard', paymentSourceId: cardId, paidByMemberId: user.uid,
    financialStatus: 'invoice',
  });
  await db.doc(`financialOperations/${cardId}:${transactionId}:card-purchase:v1`).set({
    transactionId, cardId, amount: 60, operationType: 'creditCardPurchase', state: 'applied',
  });

  const result = await call({transactionId, transactionWalletId: 'principal'}, user.idToken);
  assert.equal(result.http, 403, JSON.stringify(result));
  assert.equal((await invoice.get()).data().total, 60);
  assert.equal((await card.get()).data().usedLimit, 60);
  assert.equal((await transaction.get()).data().financialStatus, 'invoice');
});

test('reverses a balance-card purchase by restoring its stored value and auditing the operation', async () => {
  const user = await createUser();
  const transactionId = `reversal-balance-${user.uid}`;
  const cardId = `balance-card-${user.uid}`;
  const card = db.doc(`creditCards/${cardId}`);
  const transaction = db.doc(`users/${user.uid}/transactions/${transactionId}`);
  const charge = card.collection('charges').doc(transactionId);
  await db.doc(`users/${user.uid}/wallets/principal`).set({
    ownerId: user.uid, type: 'individual', balance: 300,
  });
  await card.set({
    ownerMemberId: user.uid, modality: 'balance', balanceAmount: 15, isActive: true,
  });
  await charge.set({transactionId, amount: 35});
  await transaction.set({
    id: transactionId, description: 'Compra no cartão saldo', value: 35, type: 'expense',
    walletId: 'principal', paymentMethod: 'creditCard', paymentSourceId: cardId,
    paidByMemberId: user.uid, financialStatus: 'settled',
  });
  await db.doc(`financialOperations/${cardId}:${transactionId}:balance-card-purchase:v1`).set({
    transactionId, cardId, amount: 35, operationType: 'balanceCardPurchase', state: 'applied',
  });

  const result = await call({transactionId, transactionWalletId: 'principal'}, user.idToken);
  assert.equal(result.http, 200, JSON.stringify(result));
  assert.equal((await card.get()).data().balanceAmount, 50);
  assert.equal((await charge.get()).data().state, 'reversed');
  assert.equal((await transaction.get()).data().financialStatus, 'reversed');
  assert.equal((await db.doc(`financialOperations/${cardId}:${transactionId}:balance-card-purchase:v1`).get()).data().state, 'reversed');
});
