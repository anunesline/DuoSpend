'use strict';

const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {settlementSourceToken} = require('../settlement-source');

assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
admin.initializeApp({projectId: 'demo-orbit-security'});

async function main() {
  const db = admin.firestore();
  const auth = admin.auth();
  const payerUid = 'a02-acceptance-android-payer';
  const receiverUid = 'a02-acceptance-android-receiver';
  const walletId = 'a02-acceptance-android-wallet';
  const principal = db.doc(`users/${payerUid}/wallets/principal`);
  const wallet = db.doc(`wallets/${walletId}`);
  if (process.argv[2] === '--verify') {
    const txId = 'a02-acceptance-android-transaction';
    const token = settlementSourceToken('shared-acceptance', txId);
    const reconciliationId = `${walletId}:source:${token}`;
    const [principalDoc, walletDoc, txDoc, sourceDoc, reconciliationDoc,
      impactDoc, reconciliationOperationDoc, settlements, sources,
      operations, supersessions] = await Promise.all([
      principal.get(), wallet.get(), wallet.collection('transactions').doc(txId).get(),
      wallet.collection('settlementSources').doc(token).get(),
      db.collection('settlementReconciliations').doc(reconciliationId).get(),
      db.collection('financialOperations').doc(`${txId}:wallet-impact:v1`).get(),
      db.collection('financialOperations').doc(`${reconciliationId}:settlement-reconciliation`).get(),
      wallet.collection('settlements').get(), wallet.collection('settlementSources').get(),
      db.collection('financialOperations').get(), wallet.collection('settlementSupersessions').get(),
    ]);
    assert.equal(principalDoc.data()?.balance, 91.88);
    assert.equal(txDoc.data()?.confirmationStatus, 'accepted');
    assert.equal(walletDoc.data()?.settlementGraphRevision, 1);
    assert.equal(walletDoc.data()?.pendingSettlementReconciliationId, null);
    assert.equal(walletDoc.data()?.lastAppliedSettlementReconciliationId, reconciliationId);
    assert.equal(sourceDoc.data()?.actorUserId, receiverUid);
    assert.equal(sourceDoc.data()?.sourceKey, txId);
    assert.equal(reconciliationDoc.data()?.status, 'applied');
    assert.equal(impactDoc.exists, true);
    assert.equal(reconciliationOperationDoc.exists, true);
    assert.equal(settlements.size, 1);
    assert.equal(settlements.docs[0].data().amountCents, 812);
    assert.equal(sources.size, 1);
    assert.equal(operations.size, 2);
    assert.equal(supersessions.size, 0);
    process.stdout.write(`A02_ACCEPTANCE_FINANCE_VERIFY_PASS balance=91.88 transactions=1 ledger=${operations.size} sources=${sources.size} reconciliations=1 settlements=${settlements.size} supersessions=${supersessions.size}\n`);
    return;
  }
  assert.equal((await principal.get()).exists, false);
  assert.equal((await wallet.get()).exists, false);
  for (const [uid, role] of [[payerUid, 'payer'], [receiverUid, 'receiver']]) {
    await auth.createUser({uid, email: `a02-acceptance-android-${role}@example.test`,
      password: 'OrbitA02Demo2026!', emailVerified: true});
    await db.doc(`users/${uid}`).create({uid});
  }
  await principal.create({id: 'principal', type: 'individual',
    ownerId: payerUid, memberIds: [payerUid], balance: 100});
  await wallet.create({id: walletId, name: 'A02', type: 'shared',
    ownerId: payerUid, memberIds: [payerUid, receiverUid], balance: 0});
  process.stdout.write(`A02_ACCEPTANCE_FIXTURE_PASS wallet=${walletId} payer=${payerUid} receiver=${receiverUid}\n`);
}

main().catch(error => {
  process.stderr.write(`${error.stack || error}\n`);
  process.exitCode = 1;
});
