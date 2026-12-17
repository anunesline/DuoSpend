'use strict';

const assert = require('node:assert/strict');
const admin = require('firebase-admin');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
admin.initializeApp({projectId: 'demo-orbit-security'});

const walletId = 'a02-amendment-r5-wallet';
const transactionId = 'a02-amendment-r5-transaction';
const alternateId = 'a02-amendment-r5-alternate';
const payer = 'a02-amendment-r5-payer';
const receiver = 'a02-amendment-r5-receiver';
const outsider = 'a02-amendment-r5-outsider';
const reconciliationId = `${walletId}:${transactionId}:1`;

async function inspect(db, phase) {
  const [principal, alternate, receiverPrincipal, transaction, originalOperation,
    amendmentOperation, reconciliation, projectionOperation, wallet, settlements,
    supersessions, commands, transactionOperations] = await Promise.all([
    db.doc(`users/${payer}/wallets/principal`).get(),
    db.doc(`wallets/${alternateId}`).get(),
    db.doc(`users/${receiver}/wallets/principal`).get(),
    db.doc(`wallets/${walletId}/transactions/${transactionId}`).get(),
    db.doc(`financialOperations/${transactionId}:wallet-impact:v1`).get(),
    db.doc(`financialOperations/${transactionId}:financial-amendment:1`).get(),
    db.doc(`settlementReconciliations/${reconciliationId}`).get(),
    db.doc(`financialOperations/${reconciliationId}:settlement-reconciliation`).get(),
    db.doc(`wallets/${walletId}`).get(),
    db.collection(`wallets/${walletId}/settlements`).get(),
    db.collection(`wallets/${walletId}/settlementSupersessions`).get(),
    db.collection('financialCommands').where('transactionId', '==', transactionId).get(),
    db.collection('financialOperations').where('transactionId', '==', transactionId).get(),
  ]);
  const committed = phase !== '--before';
  const recovered = phase === '--recovered';
  assert.equal(principal.data()?.balance, committed ? 100 : 90);
  assert.equal(alternate.data()?.balance, committed ? 90 : 100);
  assert.equal(receiverPrincipal.data()?.balance, 50);
  assert.equal(transaction.data()?.financialRevision ?? 0, committed ? 1 : 0);
  assert.equal(transaction.data()?.paymentSourceId, committed ? alternateId : 'principal');
  assert.equal(transaction.data()?.value, 10);
  assert.equal(originalOperation.exists, true);
  assert.equal(amendmentOperation.exists, committed);
  assert.equal(reconciliation.exists, committed);
  assert.equal(projectionOperation.exists, recovered);
  assert.equal(commands.size, committed ? 1 : 0);
  assert.equal(transactionOperations.size, committed ? 2 : 1);
  assert.equal(wallet.data()?.settlementGraphRevision, committed ? 2 : 1);
  assert.equal(wallet.data()?.pendingSettlementReconciliationId ?? null,
    committed && !recovered ? reconciliationId : null);
  assert.equal(settlements.size, 1);
  assert.equal(settlements.docs[0].data()?.status, 'settled');
  assert.equal(settlements.docs[0].data()?.amountCents, 1000);
  assert.equal(supersessions.size, 0);
  if (committed) {
    assert.equal(amendmentOperation.data()?.actorUserId, payer);
    assert.deepEqual(amendmentOperation.data()?.effects.map(({deltaCents}) => deltaCents), [1000, -1000]);
    assert.equal(reconciliation.data()?.status, recovered ? 'applied' : 'pending');
    assert.equal(reconciliation.data()?.graphRevision, 2);
  }
  process.stdout.write(`A02_AMENDMENT_${phase.slice(2).toUpperCase()}_PASS payer=${principal.data()?.balance} alternate=${alternate.data()?.balance} receiver=50 revision=${transaction.data()?.financialRevision ?? 0} ledger=${Number(originalOperation.exists) + Number(amendmentOperation.exists) + Number(projectionOperation.exists)} commands=${commands.size} reconciliation=${reconciliation.data()?.status ?? 'none'} settlements=${settlements.size}\n`);
}

async function main() {
  const db = admin.firestore();
  const phase = process.argv[2];
  if (['--before', '--committed', '--recovered'].includes(phase)) return inspect(db, phase);
  if (phase === '--negative') {
    const commandDocs = await db.collection('financialCommands')
      .where('transactionId', '==', transactionId).get();
    assert.equal(commandDocs.size, 1);
    const commandId = commandDocs.docs[0].data().commandId;
    const payload = {transactionId, transactionWalletId: walletId,
      commandId, expectedRevision: 0,
      amendment: {paymentSourceId: alternateId, paidByMemberId: payer},
      reason: 'Fonte conferida pelo titular'};
    const authBase = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
    const token = async role => {
      const response = await fetch(`${authBase}/accounts:signInWithPassword?key=demo`, {
        method: 'POST', headers: {'content-type': 'application/json'},
        body: JSON.stringify({email: `a02-amendment-r5-${role}@example.test`,
          password: 'OrbitA02Demo2026!', returnSecureToken: true}),
      });
      assert.equal(response.ok, true);
      return (await response.json()).idToken;
    };
    const payerToken = await token('payer');
    const receiverToken = await token('receiver');
    const outsiderToken = await token('outsider');
    const deny = async (scenario, idToken, request) => {
      const response = await fetch('http://127.0.0.1:5001/demo-orbit-security/us-central1/amendSettledTransaction', {
        method: 'POST', headers: {'content-type': 'application/json',
          ...(idToken ? {authorization: `Bearer ${idToken}`} : {})},
        body: JSON.stringify({data: request}),
      });
      assert.notEqual(response.status, 200, scenario);
      await inspect(db, '--recovered');
      process.stdout.write(`A02_AMENDMENT_NEGATIVE_PASS scenario=${scenario} http=${response.status}\n`);
    };
    await deny('unauthenticated', null, payload);
    await deny('outsider', outsiderToken, payload);
    await deny('other_actor_replay', receiverToken, payload);
    await deny('divergent_payload', payerToken, {...payload,
      amendment: {paymentSourceId: 'principal', paidByMemberId: payer}});
    await deny('divergent_wallet', payerToken, {...payload,
      transactionWalletId: alternateId});
    await deny('before_commit_invalid_source', payerToken, {...payload,
      commandId: `${commandId}-new`, amendment: {paymentSourceId: 'missing-wallet',
        paidByMemberId: payer}});
    const wallet = db.doc(`wallets/${walletId}`);
    await wallet.update({memberIds: [receiver]});
    try {
      await deny('removed_member', payerToken, payload);
    } finally {
      await wallet.update({memberIds: [payer, receiver]});
    }
    return;
  }
  assert.equal(phase, '--seed');
  assert.equal((await db.doc(`wallets/${walletId}`).get()).exists, false);
  for (const [uid, role] of [[payer, 'payer'], [receiver, 'receiver'], [outsider, 'outsider']]) {
    await admin.auth().createUser({uid, email: `a02-amendment-r5-${role}@example.test`,
      password: 'OrbitA02Demo2026!', emailVerified: true});
    await db.doc(`users/${uid}`).create({uid});
  }
  await db.doc(`users/${payer}/wallets/principal`).create({id: 'principal',
    type: 'individual', ownerId: payer, memberIds: [payer], balance: 90});
  await db.doc(`users/${receiver}/wallets/principal`).create({id: 'principal',
    type: 'individual', ownerId: receiver, memberIds: [receiver], balance: 50});
  await db.doc(`wallets/${alternateId}`).create({id: alternateId, type: 'individual',
    ownerId: payer, memberIds: [payer], balance: 100});
  await db.doc(`wallets/${walletId}`).create({id: walletId, type: 'shared',
    ownerId: payer, memberIds: [payer, receiver], balance: 0,
    settlementGraphRevision: 1});
  await db.doc(`wallets/${walletId}/transactions/${transactionId}`).create({
    id: transactionId, walletId, type: 'expense', value: 10,
    description: 'Compra compartilhada A02', date: '2026-12-11T00:00:00.000Z',
    financialStatus: 'settled', financialRevision: 0, paymentSourceId: 'principal',
    paidByMemberId: payer, createdByUserId: payer, paymentMethod: 'pix',
    memberShares: {[receiver]: 10}, splitType: 'custom', purchaseFor: 'both',
    confirmationStatus: 'accepted',
  });
  await db.doc(`financialOperations/${transactionId}:wallet-impact:v1`).create({
    operationId: `${transactionId}:wallet-impact:v1`, transactionId,
    sourceId: 'principal', amount: 10, direction: 'debit', state: 'applied',
    transactionPath: `wallets/${walletId}/transactions/${transactionId}`,
  });
  await db.doc(`wallets/${walletId}/settlements/prior-settled`).create({
    id: 'prior-settled', walletId, fromMemberId: receiver, toMemberId: payer,
    amount: 10, amountCents: 1000, status: 'settled',
  });
  process.stdout.write(`A02_AMENDMENT_FIXTURE_PASS wallet=${walletId} transaction=${transactionId}\n`);
}

main().catch(error => { process.stderr.write(`${error.stack || error}\n`); process.exitCode = 1; });
