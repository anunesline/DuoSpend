const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');

if (!admin.apps.length) admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
const auth = admin.auth();
const authBase = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const callableUrl = 'http://127.0.0.1:5001/demo-orbit-security/us-central1/reverseSettledTransaction';
let sequence = 0;

async function user() {
  sequence += 1;
  const email = `reversal-${sequence}@example.test`;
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

async function call({transactionId, transactionWalletId = 'principal', idToken, reason}) {
  const response = await fetch(callableUrl, {
    method: 'POST',
    headers: {'content-type': 'application/json', authorization: `Bearer ${idToken}`},
    body: JSON.stringify({data: {transactionId, transactionWalletId, reason}}),
  });
  return {http: response.status, body: await response.json()};
}

test('reverses a settled wallet expense once and preserves its original record', async () => {
  const owner = await user();
  const id = `reversal-wallet-${owner.uid}`;
  await db.doc(`users/${owner.uid}/wallets/principal`).set({
    ownerId: owner.uid, type: 'individual', balance: 75,
  });
  const original = {
    id, walletId: 'principal', type: 'expense', value: 25, description: 'Teste de estorno',
    financialStatus: 'settled', financialSettledAt: '2026-10-01T12:00:00.000Z',
    paymentSourceId: 'principal', paymentMethod: 'pix', paidByMemberId: owner.uid,
  };
  await db.doc(`users/${owner.uid}/transactions/${id}`).set(original);
  await db.doc(`financialOperations/${id}:wallet-impact:v1`).set({
    transactionId: id, sourceId: 'principal', amount: 25, direction: 'debit', state: 'applied',
  });

  const first = await call({transactionId: id, idToken: owner.idToken, reason: 'Lançamento incorreto'});
  assert.equal(first.http, 200, JSON.stringify(first.body));
  assert.equal(first.body.result.idempotent, false);
  assert.equal((await db.doc(`users/${owner.uid}/wallets/principal`).get()).data().balance, 100);
  const reversed = (await db.doc(`users/${owner.uid}/transactions/${id}`).get()).data();
  assert.equal(reversed.financialStatus, 'reversed');
  assert.equal(reversed.description, original.description);
  assert.equal(reversed.value, original.value);
  assert.ok(reversed.financialReversedAt);
  assert.equal((await db.doc(`financialOperations/${id}:financial-reversal:v1`).get()).data().state, 'applied');

  const second = await call({transactionId: id, idToken: owner.idToken});
  assert.equal(second.http, 200, JSON.stringify(second.body));
  assert.equal(second.body.result.idempotent, true);
  assert.equal((await db.doc(`users/${owner.uid}/wallets/principal`).get()).data().balance, 100);
});

test('reverses an unpaid credit-card purchase against its invoice and used limit', async () => {
  const owner = await user();
  const id = `reversal-credit-${owner.uid}`;
  const cardId = `card-credit-${owner.uid}`;
  const invoiceId = '2026-11';
  await db.doc(`wallets/shared-${owner.uid}`).set({
    ownerId: owner.uid, memberIds: [owner.uid], type: 'shared',
  });
  await db.doc(`creditCards/${cardId}`).set({
    ownerMemberId: owner.uid, modality: 'credit', usedLimit: 80, isActive: true,
  });
  await db.doc(`creditCards/${cardId}/invoices/${invoiceId}`).set({
    id: invoiceId, cardId, ownerMemberId: owner.uid, total: 50, status: 'open',
  });
  await db.doc(`creditCards/${cardId}/charges/${id}`).set({
    transactionId: id, invoiceId, amount: 20,
  });
  await db.doc(`financialOperations/${cardId}:${id}:card-purchase:v1`).set({
    transactionId: id, amount: 20, state: 'applied',
  });
  await db.doc(`wallets/shared-${owner.uid}/transactions/${id}`).set({
    id, walletId: `shared-${owner.uid}`, type: 'expense', value: 20,
    financialStatus: 'invoice', paymentMethod: 'creditCard', paymentSourceId: cardId,
    paidByMemberId: owner.uid, description: 'Compra no cartão',
  });

  const result = await call({transactionId: id, transactionWalletId: `shared-${owner.uid}`, idToken: owner.idToken});
  assert.equal(result.http, 200, JSON.stringify(result.body));
  assert.equal((await db.doc(`creditCards/${cardId}/invoices/${invoiceId}`).get()).data().total, 30);
  assert.equal((await db.doc(`creditCards/${cardId}`).get()).data().usedLimit, 60);
  assert.ok((await db.doc(`creditCards/${cardId}/charges/${id}`).get()).data().reversedAt);
  assert.equal((await db.doc(`wallets/shared-${owner.uid}/transactions/${id}`).get()).data().financialStatus, 'reversed');
});

test('reverses a balance-card purchase by restoring the card balance', async () => {
  const owner = await user();
  const id = `reversal-balance-${owner.uid}`;
  const cardId = `card-balance-${owner.uid}`;
  await db.doc(`wallets/shared-${owner.uid}`).set({
    ownerId: owner.uid, memberIds: [owner.uid], type: 'shared',
  });
  await db.doc(`creditCards/${cardId}`).set({
    ownerMemberId: owner.uid, modality: 'balance', balanceAmount: 5, isActive: true,
  });
  await db.doc(`creditCards/${cardId}/charges/${id}`).set({
    transactionId: id, amount: 15,
  });
  await db.doc(`financialOperations/${cardId}:${id}:balance-card-purchase:v1`).set({
    transactionId: id, amount: 15, state: 'applied',
  });
  await db.doc(`wallets/shared-${owner.uid}/transactions/${id}`).set({
    id, walletId: `shared-${owner.uid}`, type: 'expense', value: 15,
    financialStatus: 'settled', paymentMethod: 'creditCard', paymentSourceId: cardId,
    paidByMemberId: owner.uid, description: 'Compra no cartão saldo',
  });

  const result = await call({transactionId: id, transactionWalletId: `shared-${owner.uid}`, idToken: owner.idToken});
  assert.equal(result.http, 200, JSON.stringify(result.body));
  assert.equal((await db.doc(`creditCards/${cardId}`).get()).data().balanceAmount, 20);
  assert.ok((await db.doc(`creditCards/${cardId}/charges/${id}`).get()).data().reversedAt);
});
