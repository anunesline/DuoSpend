'use strict';
const assert = require('node:assert/strict');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
const admin = require('firebase-admin');
admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
async function main() {
  if (process.argv[2] === 'seed') {
    await admin.auth().createUser({uid: 'a01-other-member', email: 'a01-other-member@example.test', password: 'OrbitA01Demo123!'});
    const wallet = db.doc('wallets/a01-removed');
    await wallet.create({type: 'shared', ownerId: 'a01-other-member', memberIds: ['a01-other-member']});
    await wallet.collection('settlements').doc('removed').create({fromMemberId: 'a01-other-member', toMemberId: 'a01-normal-payer', status: 'settled'});
  }
  const modes = ['normal', 'before', 'sync', 'lost'];
  if (process.env.A01_FIXTURE_MODE) assert.ok(modes.includes(process.env.A01_FIXTURE_MODE));
  for (const mode of modes.filter(mode => !process.env.A01_FIXTURE_MODE || mode === process.env.A01_FIXTURE_MODE)) {
    const payer = `a01-${mode}-payer`, receiver = `a01-${mode}-receiver`;
    const wallet = db.doc(`wallets/a01-${mode}`), id = `a01-${mode}`;
    const from = db.doc(`users/${payer}/wallets/principal`), to = db.doc(`users/${receiver}/wallets/principal`);
    const settlement = wallet.collection('settlements').doc(id);
    if (process.argv[2] === 'seed') {
      for (const uid of [payer, receiver]) await admin.auth().createUser({uid, email: `${uid}@example.test`, password: 'OrbitA01Demo123!'});
      await Promise.all([from.create({balance: 40}), to.create({balance: 10}),
        wallet.create({type: 'shared', ownerId: payer, memberIds: [payer, receiver, ...(mode === 'lost' ? ['a01-other-member'] : [])]}),
        settlement.create({id, walletId: wallet.id, fromMemberId: payer, toMemberId: receiver, status: 'awaiting_confirmation', payerWalletId: 'principal', amount: 12.25})]);
    } else {
      assert.equal(process.argv[2], 'verify');
      const [a,b,s,rows,events] = await Promise.all([from.get(), to.get(), settlement.get(),
        wallet.collection('transactions').get(), db.collection('financialOperations').where('settlementId','==',id).get()]);
      const applied = mode !== 'before';
      assert.equal(a.data().balance, applied ? 27.75 : 40);
      assert.equal(b.data().balance, applied ? 22.25 : 10);
      assert.equal(s.data().status, applied ? 'settled' : 'awaiting_confirmation');
      assert.equal(rows.size, applied ? 1 : 0);
      assert.equal((await db.doc(`financialOperations/${id}:settlement-impact:v1`).get()).exists, applied);
      console.log(JSON.stringify({mode, balances:[a.data().balance,b.data().balance], settlement:s.data().status, transactions:rows.size, events:events.size}));
    }
  }
}
main().catch(err => {console.error(err); process.exitCode = 1;});
