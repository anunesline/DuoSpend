'use strict';

const assert = require('node:assert/strict');
const admin = require('firebase-admin');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
admin.initializeApp({projectId: 'demo-orbit-security'});

const walletId = 'a02-responsibility-r6-wallet';
const cardId = 'a02-responsibility-r6-card';
const purchaseId = 'a02-responsibility-r6-purchase';
const owner = 'a02-responsibility-r6-owner';
const member = 'a02-responsibility-r6-member';
const outsider = 'a02-responsibility-r6-outsider';
const reconciliationId = `${walletId}:${purchaseId}:1`;

async function signIn(role) {
  const response = await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo', {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email: `a02-responsibility-r6-${role}@example.test`,
      password: 'OrbitA02Demo2026!', returnSecureToken: true}),
  });
  const body = await response.json();
  assert.equal(response.ok, true, JSON.stringify(body));
  return body.idToken;
}

async function call(name, token, data) {
  const response = await fetch(`http://127.0.0.1:5001/demo-orbit-security/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json',
      ...(token ? {authorization: `Bearer ${token}`} : {})},
    body: JSON.stringify({data}),
  });
  return {status: response.status, body: await response.json()};
}

async function inspect(db, phase) {
  const [ownerBalance, memberBalance, wallet, card, purchase, charge, invoice,
    cardOperation, responsibilityOperation, projectionOperation, reconciliation,
    settlements, supersessions, commands, transactionOperations] = await Promise.all([
    db.doc(`users/${owner}/wallets/principal`).get(),
    db.doc(`users/${member}/wallets/principal`).get(),
    db.doc(`wallets/${walletId}`).get(), db.doc(`creditCards/${cardId}`).get(),
    db.doc(`wallets/${walletId}/transactions/${purchaseId}`).get(),
    db.doc(`creditCards/${cardId}/charges/${purchaseId}`).get(),
    db.doc(`creditCards/${cardId}/invoices/2026-11`).get(),
    db.doc(`financialOperations/${cardId}:${purchaseId}:card-purchase:v1`).get(),
    db.doc(`financialOperations/${purchaseId}:card-responsibility:1`).get(),
    db.doc(`financialOperations/${reconciliationId}:settlement-reconciliation`).get(),
    db.doc(`settlementReconciliations/${reconciliationId}`).get(),
    db.collection(`wallets/${walletId}/settlements`).get(),
    db.collection(`wallets/${walletId}/settlementSupersessions`).get(),
    db.collection('financialCommands').where('transactionId', '==', purchaseId).get(),
    db.collection('financialOperations').where('transactionId', '==', purchaseId).get(),
  ]);
  const committed = phase !== '--before';
  const recovered = phase === '--recovered';
  assert.equal(ownerBalance.data()?.balance, 1000);
  assert.equal(memberBalance.data()?.balance, 500);
  assert.equal(card.data()?.usedLimit, 100);
  assert.equal(invoice.data()?.total, 100);
  assert.equal(charge.data()?.amount, 100);
  assert.equal(purchase.data()?.financialRevision ?? 0, committed ? 1 : 0);
  assert.equal(purchase.data()?.responsibilityStatus, committed ? 'defined' : 'pendingOwnerDefinition');
  assert.deepEqual(purchase.data()?.memberShares, committed ? {[owner]: 25, [member]: 75} : {});
  assert.equal(cardOperation.exists, true);
  assert.equal(responsibilityOperation.exists, committed);
  assert.equal(projectionOperation.exists, recovered);
  assert.equal(reconciliation.exists, committed);
  assert.equal(wallet.data()?.settlementGraphRevision ?? 0, committed ? 1 : 0);
  assert.equal(wallet.data()?.pendingSettlementReconciliationId ?? null,
    committed && !recovered ? reconciliationId : null);
  assert.equal(settlements.size, recovered ? 1 : 0);
  assert.equal(supersessions.size, 0);
  assert.equal(commands.size, committed ? 1 : 0);
  assert.equal(transactionOperations.size, committed ? 2 : 1);
  if (committed) {
    assert.equal(responsibilityOperation.data()?.actorUserId, owner);
    assert.deepEqual(responsibilityOperation.data()?.effects, []);
    assert.equal(reconciliation.data()?.status, recovered ? 'applied' : 'pending');
    assert.equal(reconciliation.data()?.graphRevision, 1);
  }
  if (recovered) assert.equal(settlements.docs[0].data()?.amountCents, 7500);
  process.stdout.write(`A02_RESPONSIBILITY_${phase.slice(2).toUpperCase()}_PASS owner=1000 member=500 revision=${purchase.data()?.financialRevision ?? 0} ledger=${Number(cardOperation.exists) + Number(responsibilityOperation.exists) + Number(projectionOperation.exists)} commands=${commands.size} reconciliation=${reconciliation.data()?.status ?? 'none'} settlements=${settlements.size} invoice=${invoice.data()?.total}\n`);
}

async function main() {
  const db = admin.firestore();
  const phase = process.argv[2];
  if (['--before', '--committed', '--recovered'].includes(phase)) return inspect(db, phase);
  if (phase === '--negative') {
    const commands = await db.collection('financialCommands')
      .where('transactionId', '==', purchaseId).get();
    assert.equal(commands.size, 1);
    const commandId = commands.docs[0].data().commandId;
    const payload = {cardId, transactionWalletId: walletId, transactionId: purchaseId,
      commandId, expectedRevision: 0, reason: 'Responsabilidade conferida pelo titular',
      memberShares: {[owner]: 25, [member]: 75}};
    const ownerToken = await signIn('owner');
    const memberToken = await signIn('member');
    const outsiderToken = await signIn('outsider');
    const deny = async (scenario, token, request) => {
      const result = await call('defineCardPurchaseResponsibilities', token, request);
      assert.notEqual(result.status, 200, scenario);
      await inspect(db, '--recovered');
      process.stdout.write(`A02_RESPONSIBILITY_NEGATIVE_PASS scenario=${scenario} http=${result.status}\n`);
    };
    await deny('unauthenticated', null, payload);
    await deny('outsider', outsiderToken, payload);
    await deny('other_actor_replay', memberToken, payload);
    await deny('divergent_wallet', ownerToken, {...payload,
      transactionWalletId: 'other-wallet'});
    await deny('divergent_payload', ownerToken, {...payload,
      memberShares: {[owner]: 50, [member]: 50}});
    await deny('divergent_revision', ownerToken, {...payload,
      expectedRevision: 1});
    await deny('before_commit_invalid_shares', ownerToken, {...payload,
      commandId: `${commandId}-new`, expectedRevision: 1,
      memberShares: {[owner]: 50, [member]: 40}});
    const wallet = db.doc(`wallets/${walletId}`);
    await wallet.update({memberIds: [member]});
    try {
      await deny('removed_owner', ownerToken, payload);
    } finally {
      await wallet.update({memberIds: [owner, member]});
    }
    return;
  }
  assert.equal(phase, '--seed');
  assert.equal((await db.doc(`wallets/${walletId}`).get()).exists, false);
  for (const [uid, role, balance] of [[owner, 'owner', 1000], [member, 'member', 500],
    [outsider, 'outsider', 300]]) {
    await admin.auth().createUser({uid, email: `a02-responsibility-r6-${role}@example.test`,
      password: 'OrbitA02Demo2026!', emailVerified: true});
    await db.doc(`users/${uid}`).create({uid});
    await db.doc(`users/${uid}/wallets/principal`).create({id: 'principal',
      type: 'individual', ownerId: uid, memberIds: [uid], balance});
  }
  await db.doc(`wallets/${walletId}`).create({id: walletId, type: 'shared',
    ownerId: owner, memberIds: [owner, member], balance: 0});
  await db.doc(`creditCards/${cardId}`).create({id: cardId, ownerMemberId: owner,
    modality: 'credit', isActive: true, sharedWithHousehold: true,
    householdWalletId: walletId, closingDay: 20, dueDay: 10,
    usedLimit: 0, balanceAmount: 500});
  for (const uid of [owner, member]) {
    await db.doc(`creditCardAccess/${uid}/cards/${cardId}`).create({authorizedUid: uid,
      cardId, ownerMemberId: owner, householdWalletId: uid === owner ? null : walletId,
      status: 'active'});
  }
  const result = await call('registerCreditCardPurchase', await signIn('member'), {
    cardId, transactionWalletId: walletId, transaction: {
      id: purchaseId, walletId, description: 'Compra R6', value: 100,
      type: 'expense', date: '2026-11-19T12:00:00.000Z',
      paymentMethod: 'creditCard', paymentSourceId: cardId,
      financialStatus: 'invoice', paidByMemberId: owner,
      memberShares: {}, splitType: 'none',
    },
  });
  assert.equal(result.status, 200, JSON.stringify(result.body));
  process.stdout.write(`A02_RESPONSIBILITY_FIXTURE_PASS wallet=${walletId} card=${cardId} purchase=${purchaseId}\n`);
}

main().catch(error => { process.stderr.write(`${error.stack || error}\n`); process.exitCode = 1; });
