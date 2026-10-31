const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {randomUUID} = require('node:crypto');

if (!admin.apps.length) admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
const auth = admin.auth();
const authBase = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const callableUrl = 'http://127.0.0.1:5001/demo-orbit-security/us-central1/acceptPartnerInvite';
let sequence = 0;

async function user({emailVerified = true, prefix = 'user'} = {}) {
  sequence += 1;
  const email = `${prefix}-${randomUUID()}@example.test`;
  const password = 'OrbitTest123!';
  const created = await auth.createUser({email, password, emailVerified});
  const response = await fetch(`${authBase}/accounts:signInWithPassword?key=demo`, {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  const body = await response.json();
  assert.equal(response.ok, true, JSON.stringify(body));
  return {uid: created.uid, email, idToken: body.idToken};
}

async function seed({id, owner, recipientEmail, members = [owner.uid], status = 'pending', ownerId = owner.uid, walletExists = true}) {
  if (walletExists) await db.doc(`wallets/${id}`).set({ownerId, memberIds: members, type: 'shared', updatedAt: 'now'});
  await db.doc(`partnerInvites/${id}`).set({
    id, walletId: id, inviterUserId: owner.uid, invitedEmail: recipientEmail,
    invitedUserId: '', status, createdAt: 'now', updatedAt: 'now',
  });
}

async function call(inviteId, idToken) {
  const response = await fetch(callableUrl, {
    method: 'POST',
    headers: {'content-type': 'application/json', authorization: `Bearer ${idToken}`},
    body: JSON.stringify({data: {inviteId}}),
  });
  const body = await response.json();
  return {http: response.status, body};
}

test('real Auth token reaches callable and atomically accepts invite', async () => {
  const owner = await user({prefix: 'owner'});
  const recipient = await user({prefix: 'recipient'});
  await seed({id: 'e2e-success', owner, recipientEmail: recipient.email});
  const result = await call('e2e-success', recipient.idToken);
  assert.equal(result.http, 200, JSON.stringify(result));
  assert.equal(result.body.result.status, 'accepted');
  assert.equal((await db.doc('partnerInvites/e2e-success').get()).data().invitedUserId, recipient.uid);
  assert.deepEqual((await db.doc('wallets/e2e-success').get()).data().memberIds, [owner.uid, recipient.uid].sort());
});

test('third party and divergent email are rejected by the real callable', async () => {
  const owner = await user({prefix: 'owner'});
  const recipient = await user({prefix: 'recipient'});
  const third = await user({prefix: 'third'});
  await seed({id: 'e2e-third', owner, recipientEmail: recipient.email});
  const thirdResult = await call('e2e-third', third.idToken);
  assert.equal(thirdResult.http, 403);
  assert.equal(thirdResult.body.error.status, 'PERMISSION_DENIED');
  assert.equal((await db.doc('partnerInvites/e2e-third').get()).data().status, 'pending');
  const divergentOwner = await user({prefix: 'owner'});
  const divergent = await user({prefix: 'different'});
  await seed({id: 'e2e-email', owner: divergentOwner, recipientEmail: recipient.email});
  const divergentResult = await call('e2e-email', divergent.idToken);
  assert.equal(divergentResult.body.error.status, 'PERMISSION_DENIED');
});

test('unverified email, cancelled and declined invites are rejected', async () => {
  const owner = await user({prefix: 'owner'});
  const unverified = await user({emailVerified: false, prefix: 'unverified'});
  await seed({id: 'e2e-unverified', owner, recipientEmail: unverified.email});
  const unverifiedResult = await call('e2e-unverified', unverified.idToken);
  assert.equal(unverifiedResult.http, 403);
  for (const status of ['cancelled', 'declined']) {
    const recipient = await user({prefix: status});
    const id = `e2e-${status}`;
    await seed({id, owner, recipientEmail: recipient.email, status});
    const result = await call(id, recipient.idToken);
    assert.equal(result.http, 403);
  }
});

test('repeat, existing member, missing wallet and owner mismatch are handled', async () => {
  const owner = await user({prefix: 'owner'});
  const recipient = await user({prefix: 'recipient'});
  await seed({id: 'e2e-repeat', owner, recipientEmail: recipient.email});
  const first = await call('e2e-repeat', recipient.idToken);
  const second = await call('e2e-repeat', recipient.idToken);
  assert.equal(first.body.result.status, 'accepted');
  assert.equal(second.body.result.idempotent, true);
  await seed({id: 'e2e-existing', owner, recipientEmail: recipient.email, members: [owner.uid, recipient.uid]});
  assert.equal((await call('e2e-existing', recipient.idToken)).body.result.idempotent, true);
  await seed({id: 'e2e-missing', owner, recipientEmail: recipient.email, walletExists: false});
  assert.equal((await call('e2e-missing', recipient.idToken)).http, 403);
  await seed({id: 'e2e-owner-mismatch', owner, recipientEmail: recipient.email, ownerId: 'other-owner'});
  assert.equal((await call('e2e-owner-mismatch', recipient.idToken)).http, 403);
});

test('two simultaneous calls produce one membership and one accepted state', async () => {
  const owner = await user({prefix: 'owner'});
  const recipient = await user({prefix: 'recipient'});
  await seed({id: 'e2e-concurrent', owner, recipientEmail: recipient.email});
  const results = await Promise.all([
    call('e2e-concurrent', recipient.idToken),
    call('e2e-concurrent', recipient.idToken),
  ]);
  assert.ok(results.every((result) => result.body.result?.status === 'accepted'));
  assert.deepEqual((await db.doc('wallets/e2e-concurrent').get()).data().memberIds, [owner.uid, recipient.uid].sort());
});
