const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {randomUUID} = require('node:crypto');

if (!admin.apps.length) admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
const auth = admin.auth();
const authBase = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const callableUrl = 'http://127.0.0.1:5001/demo-orbit-security/us-central1/setHouseholdSharing';
let sequence = 0;

async function user(prefix) {
  sequence += 1;
  const email = `${prefix}-${randomUUID()}@example.test`;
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

async function seed({cardId, owner, partner, walletId = `${cardId}-household`, shared = false}) {
  await db.doc(`wallets/${walletId}`).set({
    ownerId: owner.uid,
    memberIds: [owner.uid, partner.uid],
    type: 'shared',
  });
  await db.doc(`creditCards/${cardId}`).set({
    ownerMemberId: owner.uid,
    walletId: `${cardId}-individual`,
    householdWalletId: null,
    sharedWithHousehold: shared,
    usedLimit: 13,
    balanceAmount: 91,
    isActive: true,
  });
  await db.doc(`creditCards/${cardId}/invoices/invoice-1`).set({total: 22, status: 'open'});
  await db.doc(`creditCards/${cardId}/charges/charge-1`).set({amount: 22});
}

test('titular ativa, repete e desativa compartilhamento preservando dados financeiros', async () => {
  const owner = await user('share-owner');
  const partner = await user('share-partner');
  const cardId = `callable-card-${randomUUID()}`;
  const walletId = `${cardId}-household`;
  await seed({cardId, owner, partner, walletId});

  const first = await call({cardId, householdWalletId: walletId, enabled: true}, owner.idToken);
  assert.equal(first.http, 200, JSON.stringify(first));
  assert.equal(first.body.result.enabled, true);
  const repeat = await call({cardId, householdWalletId: walletId, enabled: true}, owner.idToken);
  assert.equal(repeat.http, 200, JSON.stringify(repeat));
  const access = await db.doc(`creditCardAccess/${partner.uid}/cards/${cardId}`).get();
  assert.equal(access.data().status, 'active');

  const disabled = await call({cardId, householdWalletId: walletId, enabled: false}, owner.idToken);
  assert.equal(disabled.http, 200, JSON.stringify(disabled));
  assert.equal((await db.doc(`creditCardAccess/${partner.uid}/cards/${cardId}`).get()).data().status, 'revoked');
  const card = (await db.doc(`creditCards/${cardId}`).get()).data();
  assert.equal(card.walletId, `${cardId}-individual`);
  assert.equal(card.usedLimit, 13);
  assert.equal(card.balanceAmount, 91);
  assert.equal((await db.doc(`creditCards/${cardId}/invoices/invoice-1`).get()).data().total, 22);
  assert.equal((await db.doc(`creditCards/${cardId}/charges/charge-1`).get()).data().amount, 22);
});

test('não titular, carteira inválida e carteira de terceiro são rejeitados sem mutação', async () => {
  const owner = await user('deny-owner');
  const partner = await user('deny-partner');
  const third = await user('deny-third');
  const cardId = `callable-deny-${randomUUID()}`;
  const walletId = `${cardId}-household`;
  await seed({cardId, owner, partner, walletId});
  await db.doc(`wallets/${cardId}-other`).set({ownerId: third.uid, memberIds: [third.uid], type: 'shared'});

  for (const [token, requestedWallet] of [[partner.idToken, walletId], [owner.idToken, `${cardId}-other`]]) {
    const result = await call({cardId, householdWalletId: requestedWallet, enabled: true}, token);
    assert.equal(result.http, 403, JSON.stringify(result));
  }
  const card = (await db.doc(`creditCards/${cardId}`).get()).data();
  assert.equal(card.sharedWithHousehold, false);
  assert.equal(card.householdWalletId, null);
});

test('carteira individual ou inexistente não ativa compartilhamento', async () => {
  const owner = await user('invalid-owner');
  const partner = await user('invalid-partner');
  const cardId = `callable-invalid-${randomUUID()}`;
  await seed({cardId, owner, partner});
  await db.doc(`wallets/${cardId}-individual`).set({ownerId: owner.uid, memberIds: [owner.uid], type: 'individual'});
  for (const householdWalletId of [`${cardId}-individual`, `${cardId}-missing`]) {
    const result = await call({cardId, householdWalletId, enabled: true}, owner.idToken);
    assert.equal(result.http, 403, JSON.stringify(result));
  }
  assert.equal((await db.doc(`creditCards/${cardId}`).get()).data().sharedWithHousehold, false);
});

test('reset do titular impede novo vínculo sem impedir revogação', async () => {
  const owner = await user('reset-owner');
  const partner = await user('reset-partner');
  const cardId = `callable-reset-${randomUUID()}`;
  const walletId = `${cardId}-household`;
  await seed({cardId, owner, partner, walletId});
  const cardRef = db.doc(`creditCards/${cardId}`);
  const accessRef = db.doc(`creditCardAccess/${partner.uid}/cards/${cardId}`);
  const resetRef = db.doc(`personalFinancialResets/${owner.uid}`);
  const grant = {cardId, householdWalletId: walletId, enabled: true};

  await resetRef.set({status: 'running'});
  const blocked = await call(grant, owner.idToken);
  assert.equal(blocked.body.error?.message, 'personal_financial_reset_in_progress');
  assert.equal((await cardRef.get()).data().householdWalletId, null);
  assert.equal((await accessRef.get()).exists, false);
  assert.equal((await cardRef.collection('authorizationEvents').get()).size, 0);

  await resetRef.update({status: 'completed'});
  assert.equal((await call(grant, owner.idToken)).http, 200);
  await resetRef.update({status: 'running'});
  assert.equal((await call({...grant, enabled: false}, owner.idToken)).http, 200);
  assert.equal((await accessRef.get()).data().status, 'revoked');
  assert.equal((await cardRef.collection('authorizationEvents').get()).size, 2);
  assert.equal((await cardRef.collection('charges').doc('charge-1').get()).data().amount, 22);
});
