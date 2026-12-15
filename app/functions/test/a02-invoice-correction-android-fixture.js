'use strict';

const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const http = require('node:http');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-orbit-security');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
admin.initializeApp({projectId: 'demo-orbit-security'});
const db = admin.firestore();
const cardId = 'a02-invoice-r7-card';
const invoiceId = '2026-11';
const walletId = 'a02-invoice-r7-wallet';
const purchaseId = 'a02-invoice-r7-purchase';
const owner = 'a02-invoice-r7-owner';
const member = 'a02-invoice-r7-member';
const outsider = 'a02-invoice-r7-outsider';
const reconciliationId = `${walletId}:${purchaseId}:1`;
const operationId = `${cardId}:${invoiceId}:invoice-purchase-amendment:2`;

async function token(role) {
  const response = await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo', {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email: `a02-invoice-r7-${role}@example.test`,
      password: 'OrbitA02Demo2026!', returnSecureToken: true}),
  });
  if (!response.ok) throw new Error(await response.text());
  return (await response.json()).idToken;
}

async function call(name, idToken, data) {
  const response = await fetch(`http://127.0.0.1:5001/demo-orbit-security/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json',
      ...(idToken ? {authorization: `Bearer ${idToken}`} : {})},
    body: JSON.stringify({data}),
  });
  return {status: response.status, body: await response.json()};
}

async function inspect(phase) {
  const [ownerWallet, memberWallet, otherWallet, wallet, card, invoice, charge,
    purchase, amendment, reconciliation, projection, commands, settlements,
    payments, supersessions] = await Promise.all([
    db.doc(`users/${owner}/wallets/principal`).get(),
    db.doc(`users/${member}/wallets/principal`).get(),
    db.doc(`users/${outsider}/wallets/principal`).get(),
    db.doc(`wallets/${walletId}`).get(),
    db.doc(`creditCards/${cardId}`).get(),
    db.doc(`creditCards/${cardId}/invoices/${invoiceId}`).get(),
    db.doc(`creditCards/${cardId}/charges/${purchaseId}`).get(),
    db.doc(`wallets/${walletId}/transactions/${purchaseId}`).get(),
    db.doc(`financialOperations/${operationId}`).get(),
    db.doc(`settlementReconciliations/${reconciliationId}`).get(),
    db.doc(`financialOperations/${reconciliationId}:settlement-reconciliation`).get(),
    db.collection('financialCommands').where('transactionId', '==', `invoice:${cardId}:${invoiceId}`).get(),
    db.collection(`wallets/${walletId}/settlements`).get(),
    db.collection(`creditCards/${cardId}/invoices/${invoiceId}/payments`).get(),
    db.collection(`wallets/${walletId}/settlementSupersessions`).get(),
  ]);
  const committed = phase !== '--before';
  const recovered = phase === '--recovered';
  assert.equal(ownerWallet.data()?.balance, 1000);
  assert.equal(memberWallet.data()?.balance, 500);
  assert.equal(otherWallet.data()?.balance, 300);
  assert.equal(wallet.data()?.settlementGraphRevision ?? 0, committed ? 1 : 0);
  assert.equal(card.data()?.usedLimit, 0);
  assert.equal(invoice.data()?.invoiceRevision, committed ? 2 : 1);
  assert.equal(invoice.data()?.obligationAmountCents, committed ? 80000 : 100000);
  assert.equal(invoice.data()?.paymentsAppliedCents, 100000);
  assert.equal(charge.data()?.currentAmountCents ?? charge.data()?.amountCents,
    committed ? 80000 : 100000);
  assert.equal(purchase.data()?.value, committed ? 800 : 1000);
  assert.equal(purchase.data()?.financialRevision ?? 0, committed ? 1 : 0);
  assert.deepEqual(purchase.data()?.memberShares,
    committed ? {[owner]: 320, [member]: 480} : {[owner]: 400, [member]: 600});
  assert.equal(amendment.exists, committed);
  assert.equal(reconciliation.exists, committed);
  assert.equal(reconciliation.data()?.status, recovered ? 'applied' : committed ? 'pending' : undefined);
  assert.equal(projection.exists, recovered);
  const amendments = commands.docs.filter((doc) => doc.data().operationType === 'invoicePurchaseAmended');
  assert.equal(amendments.length, committed ? 1 : 0);
  assert.equal(settlements.size, recovered ? 1 : 0);
  if (recovered) assert.equal(settlements.docs[0].data()?.amountCents, 48000);
  assert.equal(payments.size, 1);
  assert.equal(supersessions.size, 0);
  process.stdout.write(`A02_INVOICE_R7_${phase.slice(2).toUpperCase()}_PASS owner=1000 member=500 outsider=300 invoiceRevision=${invoice.data()?.invoiceRevision} transactionRevision=${purchase.data()?.financialRevision ?? 0} amendmentCommands=${amendments.length} reconciliation=${reconciliation.data()?.status ?? 'none'} settlements=${settlements.size} payments=${payments.size}\n`);
}

async function main() {
  const phase = process.argv[2];
  if (phase === '--serve-reconciliation-failure') {
    const server = http.createServer(async (request, response) => {
      if (request.method !== 'POST' || request.url !== '/activate') {
        response.writeHead(404).end(); return;
      }
      try {
        const reconciliation = await db.doc(`settlementReconciliations/${reconciliationId}`).get();
        assert.equal(reconciliation.data()?.status, 'pending');
        await db.doc(`personalFinancialResets/${member}`).create({
          status: 'running', commandId: 'a02-r7-reconciliation-failure-fixture',
        });
        response.writeHead(200, {'content-type': 'text/plain'}).end('marker installed');
      } catch (error) {
        response.writeHead(409, {'content-type': 'text/plain'}).end(String(error));
      }
    });
    await new Promise((resolve) => server.listen(8318, '127.0.0.1', resolve));
    process.stdout.write('A02_INVOICE_R7_FAILURE_HOOK_READY 127.0.0.1:8318\n');
    return new Promise(() => {});
  }
  if (phase === '--blocked') {
    assert.equal((await db.doc(`personalFinancialResets/${member}`).get()).data()?.status,
      'running');
    return inspect('--committed');
  }
  if (phase === '--release') {
    assert.equal((await db.doc(`settlementReconciliations/${reconciliationId}`).get())
      .data()?.status, 'pending');
    await db.doc(`personalFinancialResets/${member}`).delete();
    process.stdout.write('A02_INVOICE_R7_FAILURE_RELEASED\n');
    return;
  }
  if (['--before', '--committed', '--recovered'].includes(phase)) return inspect(phase);
  if (phase === '--negative') {
    const commands = await db.collection('financialCommands').where('transactionId', '==',
      `invoice:${cardId}:${invoiceId}`).get();
    const amendments = commands.docs.filter((doc) => doc.data().operationType === 'invoicePurchaseAmended');
    assert.equal(amendments.length, 1);
    const command = amendments[0].data();
    const payload = {cardId, invoiceId, transactionId: purchaseId,
      transactionWalletId: walletId, commandId: command.commandId,
      expectedRevision: 1, newAmountCents: 80000,
      memberShares: {[owner]: 32000, [member]: 48000},
      reason: 'Correção validada', metadata: command.payload.metadata};
    const ownerToken = await token('owner');
    const memberToken = await token('member');
    const outsiderToken = await token('outsider');
    const deny = async (scenario, idToken, request) => {
      const result = await call('amendReopenedCreditCardPurchase', idToken, request);
      assert.notEqual(result.status, 200, scenario);
      await inspect('--recovered');
      process.stdout.write(`A02_INVOICE_R7_NEGATIVE_PASS ${scenario} http=${result.status}\n`);
    };
    await deny('unauthenticated', null, payload);
    await deny('outsider', outsiderToken, payload);
    await deny('other_actor', memberToken, payload);
    await deny('divergent_wallet', ownerToken, {...payload, transactionWalletId: 'other'});
    await deny('divergent_amount', ownerToken, {...payload, newAmountCents: 81000});
    await deny('divergent_revision', ownerToken, {...payload, expectedRevision: 99});
    await deny('invalid_purchase', ownerToken, {...payload, transactionId: 'other'});
    await db.doc(`wallets/${walletId}`).update({memberIds: [member]});
    try { await deny('removed_owner', ownerToken, payload); }
    finally { await db.doc(`wallets/${walletId}`).update({memberIds: [owner, member]}); }
    return;
  }
  assert.equal(phase, '--seed');
  assert.equal((await db.doc(`wallets/${walletId}`).get()).exists, false);
  for (const [uid, role, balance] of [[owner, 'owner', 1000],
    [member, 'member', 500], [outsider, 'outsider', 300]]) {
    await admin.auth().createUser({uid, email: `a02-invoice-r7-${role}@example.test`,
      password: 'OrbitA02Demo2026!', emailVerified: true});
    await db.doc(`users/${uid}`).create({uid});
    await db.doc(`users/${uid}/wallets/principal`).create({id: 'principal',
      type: 'individual', ownerId: uid, memberIds: [uid], balance});
  }
  await db.doc(`wallets/${walletId}`).create({id: walletId, type: 'shared',
    ownerId: owner, memberIds: [owner, member], balance: 0,
    settlementGraphRevision: 0});
  await db.doc(`creditCards/${cardId}`).create({id: cardId, ownerMemberId: owner,
    modality: 'credit', isActive: true, sharedWithHousehold: true,
    householdWalletId: walletId, usedLimit: 0, closingDay: 20, dueDay: 10});
  await db.doc(`creditCards/${cardId}/invoices/${invoiceId}`).create({
    id: invoiceId, cardId, ownerMemberId: owner, referenceYear: 2026,
    referenceMonth: 11, total: 1000, initialBalance: 0, status: 'paid',
    paidAt: '2026-11-10T10:00:00.000Z', paymentWalletId: 'principal',
    createdAt: '2026-11-01T00:00:00.000Z', updatedAt: '2026-11-10T10:00:00.000Z',
  });
  await db.doc(`creditCards/${cardId}/charges/${purchaseId}`).create({
    transactionId: purchaseId, invoiceId, amount: 1000, amountCents: 100000,
    createdAt: '2026-11-01T00:00:00.000Z',
  });
  await db.doc(`wallets/${walletId}/transactions/${purchaseId}`).create({
    id: purchaseId, walletId, type: 'expense', value: 1000,
    paymentMethod: 'creditCard', paymentSourceId: cardId, paidByMemberId: owner,
    financialStatus: 'invoice', isSettledByInvoice: true,
    memberShares: {[owner]: 400, [member]: 600}, splitType: 'custom',
    responsibilityStatus: 'defined', financialRevision: 0,
    date: '2026-11-01T12:00:00.000Z', dueDate: '2026-11-10T00:00:00.000Z',
    description: 'Compra compartilhada', category: 'Outros', subcategory: '',
    createdAt: '2026-11-01T00:00:00.000Z', createdByUserId: owner,
  });
  await db.doc(`financialOperations/${cardId}:${invoiceId}:invoice-payment:v1`).create({
    operationId: `${cardId}:${invoiceId}:invoice-payment:v1`, cardId, invoiceId,
    operationType: 'creditCardInvoicePayment', sourceId: 'principal',
    amount: 1000, amountCents: 100000, state: 'applied', actorUserId: owner,
    appliedAt: '2026-11-10T10:00:00.000Z', createdAt: '2026-11-10T10:00:00.000Z',
  });
  const reopened = await call('reopenCreditCardInvoice', await token('owner'), {
    cardId, invoiceId, commandId: 'a02-invoice-r7-reopen', expectedRevision: 0,
    reason: 'Correção de compra', confirmed: true,
  });
  assert.equal(reopened.status, 200, JSON.stringify(reopened.body));
  await inspect('--before');
}

main().catch(error => {process.stderr.write(`${error.stack || error}\n`); process.exitCode = 1;});
