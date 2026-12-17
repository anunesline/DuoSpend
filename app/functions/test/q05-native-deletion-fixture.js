'use strict';

const assert = require('node:assert/strict');
const admin = require('firebase-admin');

assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
const uid = process.env.Q05_DELETION_UID;
assert.match(uid, /^q05native-[a-z0-9]+$/);
admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
const solo = db.doc(`wallets/${uid}-solo`);
const shared = db.doc(`wallets/${uid}-shared`);
const primary = db.doc(`users/${uid}/transactions/solo`);
const joint = shared.collection('transactions').doc('shared');
const card = shared.collection('transactions').doc('card');
const charge = db.doc(`creditCards/${uid}-card/charges/card`);
const invoice = db.doc(`creditCards/${uid}-card/invoices/invoice`);
const record = (ref, wallet, method = 'pix') => ({id: ref.id, walletId: wallet.id,
  financialStatus: 'pending', paymentMethod: method, type: 'expense', value: 10});

async function main() {
  if (process.argv[2] === 'verify') {
    const [a, b, c, d, e, f, g] = await db.getAll(primary, joint, card, solo, shared, charge, invoice);
    assert.equal(a.exists, false);
    assert.equal(b.exists, false);
    assert.deepEqual(c.data(), record(card, shared, 'creditCard'));
    assert.equal(d.data().balance, 20);
    assert.equal(e.data().balance, 30);
    assert.deepEqual(f.data(), {invoiceId: 'invoice', amountCents: 1000});
    assert.deepEqual(g.data(), {totalCents: 1000, status: 'open'});
    console.log('Native Q-05 fixture: deletions and card history verified.');
    return;
  }
  assert.equal(process.argv[2], 'seed');
  const endpoint = await fetch('http://127.0.0.1:5001/demo-orbit-security/us-central1/deletePendingTransactions', {
    method: 'POST', headers: {'Content-Type': 'application/json'}, body: '{"data":{}}',
    signal: AbortSignal.timeout(15000),
  });
  assert.ok([401, 403].includes(endpoint.status), `Callable Emulator unavailable: HTTP ${endpoint.status}`);
  await admin.auth().createUser({uid, email: `${uid}@example.test`, password: 'OrbitLocalDeletion123!'});
  const batch = db.batch();
  batch.create(solo, {id: solo.id, name: 'Solo', type: 'individual', ownerId: uid, memberIds: [uid], balance: 20});
  batch.create(shared, {id: shared.id, name: 'Nos', type: 'shared', ownerId: uid, memberIds: [uid, 'synthetic-partner'], balance: 30});
  batch.create(primary, record(primary, solo));
  batch.create(joint, record(joint, shared));
  batch.create(card, record(card, shared, 'creditCard'));
  batch.create(charge, {invoiceId: 'invoice', amountCents: 1000});
  batch.create(invoice, {totalCents: 1000, status: 'open'});
  await batch.commit();
}

main().catch(error => { console.error(error); process.exitCode = 1; });
