'use strict';

const assert = require('node:assert/strict');
const admin = require('firebase-admin');

assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
admin.initializeApp({projectId: 'demo-orbit-security'});

const walletId = 'a02-credit-r5-wallet';
const cardId = 'a02-credit-r5-card';
const transactionId = 'a02-credit-r5-transaction';
const ownerUid = 'a02-credit-r5-owner';
const memberUid = 'a02-credit-r5-member';
const outsiderUid = 'a02-credit-r5-outsider';

async function inspect(db, phase) {
  const wallet = db.doc(`wallets/${walletId}`);
  const card = db.doc(`creditCards/${cardId}`);
  const [owner, member, cardDoc, transaction, charge, invoices, operation,
    sources, settlements, supersessions, walletDoc] = await Promise.all([
    db.doc(`users/${ownerUid}/wallets/principal`).get(),
    db.doc(`users/${memberUid}/wallets/principal`).get(),
    card.get(), wallet.collection('transactions').doc(transactionId).get(),
    card.collection('charges').doc(transactionId).get(),
    card.collection('invoices').get(),
    db.doc(`financialOperations/${cardId}:${transactionId}:card-purchase:v1`).get(),
    wallet.collection('settlementSources').get(),
    wallet.collection('settlements').get(),
    wallet.collection('settlementSupersessions').get(), wallet.get(),
  ]);
  assert.equal(owner.data()?.balance, 100);
  assert.equal(member.data()?.balance, 50);
  const committed = phase !== '--before';
  assert.equal(cardDoc.data()?.usedLimit, committed ? 12.34 : 0);
  assert.equal(transaction.exists, committed);
  assert.equal(charge.exists, committed);
  assert.equal(operation.exists, committed);
  assert.equal(invoices.size, committed ? 1 : 0);
  assert.equal(sources.size, 0);
  assert.equal(settlements.size, 0);
  assert.equal(supersessions.size, 0);
  assert.equal(walletDoc.data()?.pendingSettlementReconciliationId ?? null, null);
  assert.equal(walletDoc.data()?.settlementGraphRevision ?? 0, 0);
  if (committed) {
    assert.equal(transaction.data()?.confirmationStatus, 'pending');
    assert.equal(operation.data()?.state, 'applied');
    assert.equal(charge.data()?.amountCents, 1234);
    assert.equal(invoices.docs[0].data()?.total, 12.34);
  }
  process.stdout.write(`A02_CREDIT_FINANCE_${phase.slice(2).toUpperCase()}_PASS owner=100 member=50 usedLimit=${cardDoc.data()?.usedLimit} transactions=${Number(transaction.exists)} charges=${Number(charge.exists)} invoices=${invoices.size} ledger=${Number(operation.exists)} sources=${sources.size} settlements=${settlements.size} events=${supersessions.size}\n`);
}

async function main() {
  const db = admin.firestore();
  const phase = process.argv[2];
  if (['--before', '--committed', '--recovered'].includes(phase)) {
    await inspect(db, phase);
    return;
  }
  assert.equal(phase, '--seed');
  const auth = admin.auth();
  const wallet = db.doc(`wallets/${walletId}`);
  assert.equal((await wallet.get()).exists, false);
  for (const [uid, role] of [[ownerUid, 'owner'], [memberUid, 'member'],
    [outsiderUid, 'outsider']]) {
    await auth.createUser({uid, email: `a02-credit-r5-${role}@example.test`,
      password: 'OrbitA02Demo2026!', emailVerified: true});
    await db.doc(`users/${uid}`).create({uid});
  }
  await db.doc(`users/${ownerUid}/wallets/principal`).create({
    id: 'principal', type: 'individual', ownerId: ownerUid,
    memberIds: [ownerUid], balance: 100,
  });
  await db.doc(`users/${memberUid}/wallets/principal`).create({
    id: 'principal', type: 'individual', ownerId: memberUid,
    memberIds: [memberUid], balance: 50,
  });
  await wallet.create({id: walletId, name: 'A02 crédito', type: 'shared',
    ownerId: ownerUid, memberIds: [ownerUid, memberUid], balance: 0});
  await db.doc(`creditCards/${cardId}`).create({id: cardId, name: 'Cartão A02',
    ownerMemberId: ownerUid, modality: 'credit', isActive: true,
    sharedWithHousehold: true, householdWalletId: walletId,
    creditLimit: 1000, usedLimit: 0, closingDay: 20, dueDay: 10});
  await db.doc(`creditCardAccess/${ownerUid}/cards/${cardId}`).create({
    authorizedUid: ownerUid, cardId, ownerMemberId: ownerUid,
    householdWalletId: walletId, accessKind: 'owner', status: 'active',
  });
  await db.doc(`creditCardAccess/${memberUid}/cards/${cardId}`).create({
    authorizedUid: memberUid, cardId, ownerMemberId: ownerUid,
    householdWalletId: walletId, accessKind: 'household', status: 'active',
  });
  process.stdout.write(`A02_CREDIT_FIXTURE_PASS wallet=${walletId} card=${cardId}\n`);
}

main().catch(error => {
  process.stderr.write(`${error.stack || error}\n`);
  process.exitCode = 1;
});
