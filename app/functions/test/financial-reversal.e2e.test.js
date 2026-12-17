const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');

const projectId = process.env.GCLOUD_PROJECT || 'demo-orbit-security';
if (!admin.apps.length) admin.initializeApp({projectId});
const db = admin.firestore();
const auth = admin.auth();
const authBase = `http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1`;
const callableUrl = `http://127.0.0.1:5001/${projectId}/us-central1/reverseSettledTransaction`;
let sequence = 0;

async function createUser(prefix = 'reversal') {
  sequence += 1;
  const email = `${prefix}-${Date.now()}-${sequence}@example.test`;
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

async function call(transactionId, transactionWalletId, idToken) {
  const response = await fetch(callableUrl, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      authorization: `Bearer ${idToken}`,
    },
    body: JSON.stringify({data: {transactionId, transactionWalletId}}),
  });
  return {http: response.status, body: await response.json()};
}

async function seedSettled({uid, transactionId, type = 'expense', value = 100, sourceId = 'principal', transactionWalletId = 'principal', paymentMethod = 'pix'} ) {
  const transactionRef = transactionWalletId === 'principal'
    ? db.doc(`users/${uid}/transactions/${transactionId}`)
    : db.doc(`wallets/${transactionWalletId}/transactions/${transactionId}`);
  const transactionWalletRef = transactionWalletId === 'principal'
    ? db.doc(`users/${uid}/wallets/principal`)
    : db.doc(`wallets/${transactionWalletId}`);
  const sourceRef = sourceId === 'principal'
    ? db.doc(`users/${uid}/wallets/principal`)
    : db.doc(`wallets/${sourceId}`);
  await transactionWalletRef.set(transactionWalletId === 'principal'
    ? {ownerId: uid, type: 'individual', balance: 1000}
    : {ownerId: uid, type: 'shared', memberIds: [uid], balance: 0});
  if (sourceRef.path !== transactionWalletRef.path) {
    await sourceRef.set({ownerId: uid, type: 'individual', balance: 1000});
  }
  await transactionRef.set({
    id: transactionId,
    walletId: transactionWalletId,
    type,
    value,
    financialStatus: 'settled',
    paymentSourceId: sourceId,
    paidByMemberId: uid,
    paymentMethod,
  });
  await db.doc(`financialOperations/${transactionId}:wallet-impact:v1`).set({
    operationId: `${transactionId}:wallet-impact:v1`,
    transactionId,
    sourceId,
    amount: value,
    direction: type === 'income' ? 'credit' : 'debit',
    state: 'applied',
  });
  return {transactionRef, transactionWalletRef, sourceRef};
}

test('reverses a settled expense, preserves the original and records one reversal', async () => {
  const user = await createUser();
  const transactionId = `expense-${user.uid}`;
  const refs = await seedSettled({uid: user.uid, transactionId, type: 'expense', value: 125.5});
  const marker = db.doc(`personalFinancialResets/${user.uid}`);
  await marker.set({status: 'running'});
  const blocked = await call(transactionId, 'principal', user.idToken);
  assert.equal(blocked.body.error?.message, 'personal_financial_reset_in_progress');
  assert.equal((await refs.sourceRef.get()).data().balance, 1000);
  assert.equal((await refs.transactionRef.get()).data().financialStatus, 'settled');
  assert.equal((await db.doc(`financialOperations/${transactionId}:wallet-reversal:v1`).get()).exists, false);
  await marker.update({status: 'completed'});
  const result = await call(transactionId, 'principal', user.idToken);
  assert.equal(result.http, 200, JSON.stringify(result.body));
  assert.equal(result.body.result.idempotent, false);
  assert.equal((await refs.sourceRef.get()).data().balance, 1125.5);
  const transaction = (await refs.transactionRef.get()).data();
  assert.equal(transaction.financialStatus, 'reversed');
  assert.equal(transaction.value, 125.5);
  assert.ok(transaction.financialReversedAt);
  const reversal = (await db.doc(`financialOperations/${transactionId}:wallet-reversal:v1`).get()).data();
  assert.equal(reversal.operationType, 'transactionReversal');
  assert.equal(reversal.direction, 'credit');
  assert.equal(reversal.reversesOperationId, `${transactionId}:wallet-impact:v1`);
});

test('reset ordering with reversal preserves original history and exact balance', async () => {
  const {exerciseFinancialResetOrder} = require('./reset-race-fixture');
  for (const order of ['finance-first', 'reset-first', 'simultaneous']) {
    const user = await createUser();
    const id = `reset-reverse-${user.uid}`;
    const {sourceRef, transactionRef} = await seedSettled({uid: user.uid, transactionId: id});
    const original = db.doc(`financialOperations/${id}:wallet-impact:v1`);
    const history = (await original.get()).data();
    await exerciseFinancialResetOrder({db, user, order, operation: 'reverse',
      perform: () => call(id, 'principal', user.idToken),
      verify: async applied => {
        assert.equal((await sourceRef.get()).data().balance, applied ? 1100 : 1000);
        assert.equal((await transactionRef.get()).data().financialStatus, applied ? 'reversed' : 'settled');
        assert.equal((await db.doc(`financialOperations/${id}:wallet-reversal:v1`).get()).exists, applied);
        assert.deepEqual((await original.get()).data(), history);
      }});
  }
});

test('reverses a settled income by debiting the original source', async () => {
  const user = await createUser();
  const transactionId = `income-${user.uid}`;
  const refs = await seedSettled({uid: user.uid, transactionId, type: 'income', value: 80});
  const result = await call(transactionId, 'principal', user.idToken);
  assert.equal(result.http, 200, JSON.stringify(result.body));
  assert.equal((await refs.sourceRef.get()).data().balance, 920);
  assert.equal((await refs.transactionRef.get()).data().financialStatus, 'reversed');
});

test('a repeated reversal is idempotent and never changes the balance twice', async () => {
  const user = await createUser();
  const transactionId = `repeat-${user.uid}`;
  const refs = await seedSettled({uid: user.uid, transactionId, type: 'expense', value: 45});
  const first = await call(transactionId, 'principal', user.idToken);
  const second = await call(transactionId, 'principal', user.idToken);
  assert.equal(first.http, 200, JSON.stringify(first.body));
  assert.equal(second.http, 200, JSON.stringify(second.body));
  assert.equal(second.body.result.idempotent, true);
  assert.equal((await refs.sourceRef.get()).data().balance, 1045);
});

test('rejects a pending transaction without changing its wallet', async () => {
  const user = await createUser();
  const transactionId = `pending-${user.uid}`;
  const refs = await seedSettled({uid: user.uid, transactionId});
  await refs.transactionRef.update({financialStatus: 'pending'});
  const result = await call(transactionId, 'principal', user.idToken);
  assert.notEqual(result.http, 200);
  assert.equal((await refs.sourceRef.get()).data().balance, 1000);
  assert.equal((await refs.transactionRef.get()).data().financialStatus, 'pending');
  assert.equal((await db.doc(`financialOperations/${transactionId}:wallet-reversal:v1`).get()).exists, false);
});

test('only the original payer can reverse the transaction', async () => {
  const payer = await createUser('payer');
  const other = await createUser('other');
  const transactionId = `payer-only-${payer.uid}`;
  const walletId = `payer-shared-${payer.uid}`;
  const refs = await seedSettled({uid: payer.uid, transactionId, transactionWalletId: walletId});
  await refs.transactionWalletRef.update({memberIds: [payer.uid, other.uid]});
  const result = await call(transactionId, walletId, other.idToken);
  assert.notEqual(result.http, 200);
  assert.equal((await refs.sourceRef.get()).data().balance, 1000);
  assert.equal((await refs.transactionRef.get()).data().financialStatus, 'settled');
});

test('rejects generic reversal for credit-card purchases', async () => {
  const user = await createUser();
  const transactionId = `card-${user.uid}`;
  const refs = await seedSettled({uid: user.uid, transactionId, paymentMethod: 'creditCard'});
  const result = await call(transactionId, 'principal', user.idToken);
  assert.notEqual(result.http, 200);
  assert.equal((await refs.sourceRef.get()).data().balance, 1000);
  assert.equal((await refs.transactionRef.get()).data().financialStatus, 'settled');
});

test('reverses a transaction stored in a shared wallet while crediting its original individual source', async () => {
  const user = await createUser();
  const transactionId = `shared-${user.uid}`;
  const walletId = `shared-wallet-${user.uid}`;
  const refs = await seedSettled({
    uid: user.uid,
    transactionId,
    transactionWalletId: walletId,
    sourceId: 'principal',
    type: 'expense',
    value: 30,
  });
  const result = await call(transactionId, walletId, user.idToken);
  assert.equal(result.http, 200, JSON.stringify(result.body));
  assert.equal((await refs.sourceRef.get()).data().balance, 1030);
  assert.equal((await refs.transactionRef.get()).data().financialStatus, 'reversed');
});

test('reverses the current net effect after a financial amendment without mutating its history', async () => {
  const user = await createUser('amended-reversal');
  const transactionId = `amended-${user.uid}`;
  const refs = await seedSettled({uid: user.uid, transactionId, type: 'expense', value: 100});
  const alternativeId = `alternative-${user.uid}`;
  const alternativeRef = db.doc(`wallets/${alternativeId}`);
  await alternativeRef.set({ownerId: user.uid, type: 'individual', balance: 875});
  await refs.transactionRef.update({
    value: 125.5,
    paymentSourceId: alternativeId,
    financialRevision: 1,
  });
  await db.doc(`financialOperations/${transactionId}:financial-amendment:1`).set({
    operationId: `${transactionId}:financial-amendment:1`,
    transactionId,
    operationType: 'financialAmendment',
    state: 'applied',
    nextFinancialState: {
      amountCents: 12550,
      paymentSourceId: alternativeId,
    },
  });

  const result = await call(transactionId, 'principal', user.idToken);
  assert.equal(result.http, 200, JSON.stringify(result.body));
  assert.equal((await refs.sourceRef.get()).data().balance, 1000);
  assert.equal((await alternativeRef.get()).data().balance, 1000.5);
  assert.equal((await refs.transactionRef.get()).data().financialRevision, 1);
  const amendment = await db.doc(`financialOperations/${transactionId}:financial-amendment:1`).get();
  assert.equal(amendment.data().nextFinancialState.amountCents, 12550);
  const reversal = (await db.doc(`financialOperations/${transactionId}:wallet-reversal:v1`).get()).data();
  assert.equal(reversal.reversesOperationId, `${transactionId}:financial-amendment:1`);
  assert.equal(reversal.amountCents, 12550);
});
