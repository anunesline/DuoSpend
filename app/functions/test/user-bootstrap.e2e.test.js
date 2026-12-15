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
  const email = `${randomUUID()}@example.test`;
  const password = 'OrbitDemo2026!';
  const {uid} = await admin.auth().createUser({email, password, displayName: 'Demo'});
  const response = await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo', {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  assert.equal(response.status, 200);
  return {uid, token: (await response.json()).idToken, profile: db.doc(`users/${uid}`)};
}

async function bootstrap(token, data = {}) {
  const headers = {'content-type': 'application/json'};
  if (token) headers.authorization = `Bearer ${token}`;
  const response = await fetch('http://127.0.0.1:5001/demo-orbit-security/us-central1/bootstrapUserAccount', {
    method: 'POST', headers, body: JSON.stringify({data}),
  });
  return {status: response.status, body: await response.json()};
}

test('bootstrap is authenticated, concurrent and idempotent', async () => {
  const {uid, token, profile} = await actor();
  assert.notEqual((await bootstrap()).status, 200);
  assert.notEqual((await bootstrap(token, {uid: 'another-user', balance: 100})).status, 200);
  assert.equal((await profile.get()).exists, false);
  const responses = await Promise.all([bootstrap(token), bootstrap(token)]);
  for (const response of responses) assert.deepEqual(response, {status: 200, body: {result: {ready: true}}});
  assert.equal((await profile.get()).data().uid, uid);
  const wallet = profile.collection('wallets').doc('principal');
  assert.deepEqual((await wallet.get()).data().memberIds, [uid]);
  assert.equal((await wallet.get()).data().balance, 0);
  await wallet.update({balance: 31});
  assert.equal((await bootstrap(token)).status, 200);
  assert.equal((await wallet.get()).data().balance, 31);
});

test('repairs incomplete setup without overwriting the profile or shadowing a modern wallet', async () => {
  const legacy = await actor();
  await legacy.profile.create({uid: legacy.uid, name: 'Preserve'});
  assert.equal((await bootstrap(legacy.token)).status, 200);
  assert.equal((await legacy.profile.get()).data().name, 'Preserve');
  assert.equal((await legacy.profile.collection('wallets').doc('principal').get()).exists, true);
  const modern = await actor();
  await db.collection('wallets').add({ownerId: modern.uid, type: 'individual', balance: 12});
  assert.equal((await bootstrap(modern.token)).status, 200);
  assert.equal((await modern.profile.get()).exists, true);
  assert.equal((await modern.profile.collection('wallets').doc('principal').get()).exists, false);
});

test('active reset and unresolved legacy history leave no bootstrap writes', async () => {
  const locked = await actor();
  await db.doc(`personalFinancialResets/${locked.uid}`).create({status: 'running'});
  const lockResult = await bootstrap(locked.token);
  assert.equal(lockResult.body.error.message, 'personal_financial_reset_in_progress');
  assert.equal((await locked.profile.get()).exists, false);
  assert.equal((await locked.profile.collection('wallets').doc('principal').get()).exists, false);
  const legacy = await actor();
  await legacy.profile.collection('transactions').doc('prior').create({amount: 31});
  assert.equal((await bootstrap(legacy.token)).body.error.message, 'principal_history_requires_review');
  assert.equal((await legacy.profile.get()).exists, false);
  assert.equal((await legacy.profile.collection('wallets').doc('principal').get()).exists, false);
});
