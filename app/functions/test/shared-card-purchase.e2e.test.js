'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {execFile} = require('node:child_process');
const {promisify} = require('node:util');
const {fingerprint} = require('../financial-ledger');

const projectId = process.env.GCLOUD_PROJECT || 'demo-orbit-security';
if (!admin.apps.length) admin.initializeApp({projectId});
const db = admin.firestore(); const auth = admin.auth();
const authBase = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
let sequence = 0;

async function user(label) {
  sequence += 1; const email = `${label}-${Date.now()}-${sequence}@example.test`; const password = 'OrbitTest123!';
  const created = await auth.createUser({email, password, emailVerified: true});
  const response = await fetch(`${authBase}/accounts:signInWithPassword?key=demo`, {method: 'POST', headers: {'content-type': 'application/json'}, body: JSON.stringify({email, password, returnSecureToken: true})});
  const body = await response.json(); assert.equal(response.ok, true, JSON.stringify(body));
  return {uid: created.uid, idToken: body.idToken};
}
async function call(name, actor, data) {
  const response = await fetch(`http://127.0.0.1:5001/${projectId}/us-central1/${name}`, {method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${actor.idToken}`}, body: JSON.stringify({data})});
  const body = await response.text();
  assert.match(response.headers.get('content-type') || '', /json/i, `${name}: HTTP ${response.status}: ${body.slice(0, 250)}`);
  return {status: response.status, body: JSON.parse(body)};
}
async function callUnauthenticated(name, data) {
  const response = await fetch(`http://127.0.0.1:5001/${projectId}/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json'}, body: JSON.stringify({data}),
  });
  return response.status;
}
async function discardCallableResponse(name, actor, data) {
  const response = await fetch(`http://127.0.0.1:5001/${projectId}/us-central1/${name}`, {
    method: 'POST', headers: {'content-type': 'application/json', authorization: `Bearer ${actor.idToken}`},
    body: JSON.stringify({data}),
  });
  await response.body?.cancel();
}
async function fixture({modality = 'credit'} = {}) {
  const owner = await user('owner'); const member = await user('member'); const stranger = await user('stranger');
  const walletId = `shared-${owner.uid}`; const cardId = `card-${owner.uid}`;
  await db.doc(`wallets/${walletId}`).set({ownerId: owner.uid, type: 'shared', memberIds: [owner.uid, member.uid]});
  await db.doc(`creditCards/${cardId}`).set({ownerMemberId: owner.uid, modality, isActive: true, sharedWithHousehold: true, householdWalletId: walletId, closingDay: 20, dueDay: 10, usedLimit: 0, balanceAmount: 500});
  for (const actor of [owner, member]) await db.doc(`creditCardAccess/${actor.uid}/cards/${cardId}`).set({authorizedUid: actor.uid, cardId, ownerMemberId: owner.uid, householdWalletId: actor.uid === owner.uid ? null : walletId, status: 'active'});
  return {owner, member, stranger, walletId, cardId};
}
function purchase({id, walletId, cardId, ownerId, value = 100, status = 'invoice', shares = {}}) {
  return {id, walletId, description: 'Compra compartilhada', value, type: 'expense', date: '2026-11-19T12:00:00.000Z', paymentMethod: 'creditCard', paymentSourceId: cardId, financialStatus: status, paidByMemberId: ownerId, memberShares: shares, splitType: Object.keys(shares).length ? 'custom' : 'none'};
}

test('Q-05 synthetic migration journals proven links and resumes after an aborted commit', async () => {
  const {recordLegacyLink} = require('../q05-synthetic-migration');
  const fixtureId = `case-${crypto.randomUUID()}`;
  const root = db.collection('q05SyntheticFixtures').doc(fixtureId);
  const charge = {cardId: 'card', transactionId: 'same-id', formerMemberId: 'removed-member'};
  for (const id of ['proven', 'absent', 'ambiguous']) {
    await root.collection('charges').doc(id).set(charge);
  }
  const witness = {kind: 'syntheticHistoricalReceipt', cardId: charge.cardId,
    transactionId: charge.transactionId, recordId: 'old-scope'};
  await root.collection('transactions').doc('old-scope').set({...charge, historicalReceiptId: 'receipt'});
  await root.collection('transactions').doc('new-scope').set(charge);
  await root.collection('provenance').doc('receipt').set({...witness, chargeId: 'proven', id: 'ignored-payload-id'});
  await root.collection('provenance').doc('dup-one').set({...witness, chargeId: 'ambiguous'});
  await root.collection('provenance').doc('dup-two').set({...witness, chargeId: 'ambiguous', recordId: 'new-scope'});
  const run = (chargeId, adapter = db) => recordLegacyLink(adapter, {projectId, fixtureId, chargeId});
  assert.equal((await run('absent')).status, 'absent');
  const failing = {
    collection: name => db.collection(name),
    runTransaction: callback => db.runTransaction(async tx => {
      await callback(tx);
      throw new Error('synthetic_abort_before_commit');
    }),
  };
  await assert.rejects(run('proven', failing), /synthetic_abort_before_commit/);
  assert.equal((await root.collection('linkDecisions').doc('proven').get()).exists, false);
  const [first, second] = await Promise.all([run('proven'), run('proven')]);
  assert.equal(first.status, 'proven');
  assert.equal(first.locator, root.collection('transactions').doc('old-scope').path);
  assert.deepEqual([first.idempotent, second.idempotent].sort(), [false, true]);
  assert.equal((await run('ambiguous')).status, 'ambiguous');
  assert.equal((await run('absent')).idempotent, true);
  assert.equal((await root.collection('linkDecisions').get()).size, 3);
  assert.deepEqual((await root.collection('charges').doc('proven').get()).data(), charge);
  assert.deepEqual((await root.collection('transactions').doc('new-scope').get()).data(), charge);
});

test('durable membership checkpoint survives process exit and concurrent owner recovery', async () => {
  assert.equal(projectId, 'demo-orbit-security');
  assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
  assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
  const f = await fixture();
  const checkpoint = db.doc(`cardAccessReconciliations/${f.walletId}`);
  const projection = db.doc(`creditCardAccess/${f.member.uid}/cards/${f.cardId}`);
  const history = actor => call('getCardPurchaseHistory', actor, {cardId: f.cardId});
  assert.equal((await history(f.member)).status, 403);
  assert.equal((await history(f.owner)).status, 200);
  await assert.rejects(promisify(execFile)(process.execPath, ['-e', `
    const admin = require('firebase-admin');
    const {createMembershipService} = require('../membership');
    admin.initializeApp({projectId: 'demo-orbit-security'});
    const service = createMembershipService({db: admin.firestore(), auth: admin.auth(),
      cardAccessService: {async reconcileWalletInternal() { process.exit(77); }}});
    service.removeMember(JSON.parse(process.env.ORBIT_SYNTHETIC_REMOVAL))
      .catch(error => { console.error(error.message); process.exit(1); });
  `], {cwd: __dirname, env: {...process.env, ORBIT_SYNTHETIC_REMOVAL: JSON.stringify({
    walletId: f.walletId, memberId: f.member.uid, idToken: f.owner.idToken,
  })}}), error => error.code === 77);
  assert.equal((await checkpoint.get()).data().status, 'pending');
  assert.equal((await projection.get()).data().status, 'active');
  assert.equal((await history(f.member)).status, 403);
  assert.equal((await history(f.owner)).status, 200);
  const recover = actor => call('recoverHouseholdCardAccess', actor, {walletId: f.walletId});
  assert.equal((await recover(f.member)).status, 403);
  const results = await Promise.all([recover(f.owner), recover(f.owner)]);
  assert.deepEqual(results.map(result => result.status), [200, 200], JSON.stringify(results));
  assert.equal((await checkpoint.get()).data().status, 'applied');
  assert.equal((await projection.get()).data().status, 'revoked');
  assert.equal((await recover(f.owner)).body.result.idempotent, true);
  assert.deepEqual((await db.doc(`wallets/${f.walletId}`).get()).data().memberIds, [f.owner.uid]);
  assert.equal((await history(f.member)).status, 403);
  assert.equal((await history(f.owner)).status, 200);
});

test('committed membership removal denies card history while projection reconciliation fails', async () => {
  assert.equal(projectId, 'demo-orbit-security');
  assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
  assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
  const {createMembershipService, createCardAccessService} = require('../index');
  const f = await fixture();
  const cardPath = `creditCards/${f.cardId}`;
  const chargePath = `${cardPath}/charges/legacy-charge`;
  const projection = db.doc(`creditCardAccess/${f.member.uid}/cards/${f.cardId}`);
  await Promise.all([
    projection.update({accessKind: 'household'}),
    db.doc(chargePath).set({transactionId: 'legacy-charge', amount: 12}),
    db.doc(`${cardPath}/invoices/history-test`).set({cardId: f.cardId, total: 12}),
  ]);
  const read = (actor, path) => fetch(
    `http://127.0.0.1:8080/v1/projects/${projectId}/databases/(default)/documents/${path}`,
    {headers: {authorization: `Bearer ${actor.idToken}`}},
  );
  assert.equal((await read(f.member, chargePath)).status, 200);
  const histories = [
    ['getCreditCardInvoiceHistory', {cardId: f.cardId, invoiceId: 'history-test'}],
    ['getCreditCardCreditHistory', {cardId: f.cardId}],
  ];
  for (const [name, payload] of histories) {
    assert.equal((await call(name, f.member, payload)).status, 403);
    assert.equal((await call(name, f.stranger, payload)).status, 403);
  }
  const membership = createMembershipService({db, auth, cardAccessService: {
    async reconcileWalletInternal() { throw new Error('synthetic_projection_failure'); },
  }});
  const command = {walletId: f.walletId, memberId: f.member.uid, idToken: f.owner.idToken};
  await assert.rejects(membership.removeMember(command), /synthetic_projection_failure/);
  assert.equal((await db.doc(`cardAccessReconciliations/${f.walletId}`).get()).data().status, 'failed');
  assert.deepEqual((await db.doc(`wallets/${f.walletId}`).get()).data().memberIds, [f.owner.uid]);
  assert.equal((await projection.get()).data().status, 'active');
  assert.equal((await read(f.member, cardPath)).status, 403);
  assert.equal((await read(f.member, chargePath)).status, 403);
  assert.equal((await read(f.owner, chargePath)).status, 200);
  for (const [name, payload] of histories) {
    assert.equal((await call(name, f.member, payload)).status, 403);
    assert.equal((await call(name, f.owner, payload)).status, 200);
  }
  const cardAccessService = createCardAccessService({db, auth});
  let attempts = 0;
  const retry = createMembershipService({db, auth, cardAccessService: {
    async reconcileWalletInternal(command) {
      if (++attempts === 1) throw Object.assign(new Error('synthetic_transient'), {code: 14});
      return cardAccessService.reconcileWalletInternal(command);
    },
  }});
  assert.equal((await retry.removeMember(command)).idempotent, true);
  assert.equal(attempts, 2);
  assert.equal((await projection.get()).data().status, 'revoked');
  assert.equal((await db.doc(chargePath).get()).data().amount, 12);
});

test('card registration derives ownership and keeps provenance private and unverified for deletion', async () => {
  const f = await fixture();
  const walletId = `${f.owner.uid}-foreign-registration`;
  await db.doc(`wallets/${walletId}`).set({ownerId: f.stranger.uid, type: 'individual'});
  const payload = {name: 'Cartão sintético', modality: 'credit', creditLimit: 500,
    closingDay: 20, dueDay: 10, ownerMemberId: f.stranger.uid,
    historyCompleteness: 'complete', usedLimit: 500};
  assert.equal((await call('createCreditCard', f.owner, {...payload, walletId})).status, 403);
  const result = await call('createCreditCard', f.owner, payload);
  assert.equal(result.status, 200, JSON.stringify(result.body));
  const {card} = result.body.result;
  assert.equal(card.ownerMemberId, f.owner.uid);
  assert.equal(card.usedLimit, 0);
  assert.equal((await db.doc(`creditCards/${card.id}`).get()).data().historyCompleteness, undefined);
  const state = (await db.doc(`cardLifecycle/${card.id}`).get()).data();
  assert.equal(state.origin, 'backendRegistration');
  assert.equal(state.ownerMemberId, f.owner.uid);
  assert.equal(state.state, 'active');
  assert.equal(state.historyCompleteness, 'unverified');
});

for (const barrier of ['card', 'owner']) {
test(`${barrier} lifecycle serializes credit, balance and invoice writes with state changes`, async () => {
  for (const operation of ['credit', 'balance', 'invoice']) {
    const f = await fixture({modality: operation === 'balance' ? 'balance' : 'credit'});
    const card = db.doc(`creditCards/${f.cardId}`);
    const lifecycle = db.doc(`cardLifecycle/${f.cardId}`);
    const transaction = db.doc(`wallets/${f.walletId}/transactions/lifecycle-purchase`);
    const charge = card.collection('charges').doc(transaction.id);
    await lifecycle.set({cardId: f.cardId, ownerMemberId: f.owner.uid,
      origin: 'backendRegistration', state: 'active', historyCompleteness: 'unverified'});
    const name = {credit: 'registerCreditCardPurchase', balance: 'registerBalanceCardPurchase',
      invoice: 'initializeCreditCardInvoice'}[operation];
    const payload = operation === 'invoice'
      ? {cardId: f.cardId, amount: 10, referenceDate: '2026-11-19T12:00:00.000Z'}
      : {cardId: f.cardId, transactionWalletId: f.walletId,
        transaction: purchase({id: transaction.id, walletId: f.walletId, cardId: f.cardId,
          ownerId: f.owner.uid, value: 10, status: operation === 'credit' ? 'invoice' : 'settled'})};
    const actor = barrier === 'owner' && operation === 'credit' ? f.member : f.owner;
    const error = barrier === 'owner' ? 'personal_financial_reset_in_progress' : 'card_lifecycle_write_blocked';
    const [racing] = await Promise.all([
      call(name, actor, payload),
      barrier === 'owner'
        ? db.doc(`personalFinancialResets/${f.owner.uid}`).set({status: 'running'})
        : lifecycle.update({state: 'deleting'}),
    ]);
    assert.ok([200, 403].includes(racing.status), JSON.stringify(racing));
    if (racing.status === 403) {
      assert.equal(racing.body.error.message, error);
    }
    const committed = racing.status === 200;
    assert.equal((await charge.get()).exists, operation !== 'invoice' && committed);
    assert.equal((await transaction.get()).exists, operation !== 'invoice' && committed);
    const suffix = operation === 'credit' ? 'card-purchase' : 'balance-card-purchase';
    const ledger = db.doc(`financialOperations/${f.cardId}:${transaction.id}:${suffix}:v1`);
    assert.equal((await ledger.get()).exists, operation !== 'invoice' && committed);
    assert.equal((await card.collection('invoices').get()).size, operation !== 'balance' && committed ? 1 : 0);
    const before = (await card.get()).data();
    const rejected = await call(name, actor, payload);
    assert.equal(rejected.status, 403);
    assert.equal(rejected.body.error.message, error);
    assert.deepEqual((await card.get()).data(), before);
    if (barrier === 'owner' && operation === 'invoice') {
      const registration = {name: 'Other card', modality: 'balance', balanceAmount: 10};
      const denied = await call('createCreditCard', f.owner, registration);
      assert.equal(denied.status, 403);
      assert.equal(denied.body.error.message, error);
      assert.equal((await call('createCreditCard', f.stranger, registration)).status, 200);
    }
  }
});
}

test('activation uses the same owner and lifecycle barrier without changing financial history', async () => {
  const f = await fixture();
  const card = db.doc(`creditCards/${f.cardId}`);
  const charge = card.collection('charges').doc('history');
  await charge.set({amount: 10});
  const data = {cardId: f.cardId, isActive: false};
  assert.equal((await call('setCreditCardActive', f.member, data)).status, 403);
  assert.equal((await call('setCreditCardActive', f.owner, data)).status, 200);
  assert.equal((await card.get()).data().isActive, false);
  assert.equal((await call('setCreditCardActive', f.owner, data)).body.result.idempotent, true);
  await db.doc(`personalFinancialResets/${f.owner.uid}`).set({status: 'running'});
  const blocked = await call('setCreditCardActive', f.owner, {...data, isActive: true});
  assert.equal(blocked.status, 403);
  assert.equal(blocked.body.error.message, 'personal_financial_reset_in_progress');
  assert.equal((await card.get()).data().isActive, false);
  assert.deepEqual((await charge.get()).data(), {amount: 10});
});

test('card details edit is owner-only and participates in the reset barrier', async () => {
  const f = await fixture();
  const ref = db.doc(`creditCards/${f.cardId}`);
  const principal = db.doc(`users/${f.owner.uid}/wallets/principal`);
  await principal.set({balance: 20});
  const edit = {cardId: f.cardId, walletId: 'principal', name: 'Edited', lastFourDigits: null,
    creditLimit: 500, closingDay: 20, dueDay: 10, sharedWithHousehold: true, usedLimit: 999};
  assert.equal((await call('updateCreditCardDetails', f.member, edit)).status, 403);
  assert.equal((await call('updateCreditCardDetails', f.owner, {...edit, walletId: f.walletId})).status, 403);
  assert.equal((await call('updateCreditCardDetails', f.owner, edit)).status, 200);
  const before = (await ref.get()).data();
  assert.equal(before.walletId, 'principal');
  assert.equal(before.name, 'Edited');
  assert.equal(before.usedLimit, 0);
  assert.equal(before.householdWalletId, f.walletId);
  await db.doc(`personalFinancialResets/${f.owner.uid}`).set({status: 'running'});
  const denied = await call('updateCreditCardDetails', f.owner, {...edit, name: 'Blocked'});
  assert.equal(denied.body.error?.message, 'personal_financial_reset_in_progress');
  assert.deepEqual((await ref.get()).data(), before);
});

for (const shared of [false, true]) {
  test(`real card receipt producer ${shared ? 'shared' : 'solo'} commits proof and enables item edit`, async () => {
    const f = await fixture({modality: shared ? 'balance' : 'credit'});
    const actor = shared ? f.member : f.owner;
    const name = shared ? 'registerBalanceCardPurchase' : 'registerCreditCardPurchase';
    const walletId = shared ? f.walletId : `${f.owner.uid}-solo-proof`;
    const wallet = db.doc(`wallets/${walletId}`);
    if (!shared) await wallet.set({ownerId: f.owner.uid, type: 'individual', balance: 51});
    const card = db.doc(`creditCards/${f.cardId}`);
    const suffix = shared ? 'balance-card-purchase' : 'card-purchase';
    const refs = (id) => {
      const tx = wallet.collection('transactions').doc(id);
      const receipt = db.doc(`${shared ? wallet.path : `users/${actor.uid}`}/purchases/${id}-receipt`);
      return {tx, receipt, charge: card.collection('charges').doc(id),
        op: db.doc(`financialOperations/${f.cardId}:${id}:${suffix}:v1`),
        proof: db.doc(`purchaseFinancialBindings/${fingerprint(receipt.path)}`)};
    };
    const command = id => {
      const entry = purchase({id, walletId, cardId: f.cardId, ownerId: f.owner.uid, value: 25,
        status: shared ? 'settled' : 'invoice'});
      const item = {id: 'item', name: 'Café', brand: '', quantity: 1, unit: 'un', unitPrice: 25, totalPrice: 25};
      return {cardId: f.cardId, transactionWalletId: walletId, transaction: {...entry, items: [{...item, transactionId: id}]},
        receipt: {id: `${id}-receipt`, walletId, userId: actor.uid, total: 25, purchaseDate: entry.date,
          scopeId: shared ? `household:${[f.owner.uid, f.member.uid].sort().join('|')}` : `user:${actor.uid}`,
          items: [{...item, purchaseId: `${id}-receipt`}]}};
    };
    const request = command('real');
    const record = refs('real');
    assert.equal((await call(name, f.stranger, request)).status, 403);
    assert.equal((await record.proof.get()).exists, false);
    const first = await call(name, actor, request);
    assert.equal(first.status, 200, JSON.stringify(first.body));
    const evidence = (await record.proof.get()).data();
    assert.equal(evidence.receiptPath, record.receipt.path);
    assert.equal(evidence.purchasePath, record.charge.path);
    assert.equal(evidence.operationPath, record.op.path);
    assert.equal(evidence.transactionPath, record.tx.path);
    assert.equal((await record.op.get()).data().state, 'applied');
    assert.equal((await record.op.get()).data().transactionPath, record.tx.path);
    assert.deepEqual((await record.receipt.get()).data(), request.receipt);
    assert.equal((await call(name, actor, request)).body.result.idempotent, true);
    const replay = await call(name, actor, {...request, receipt: {...request.receipt, merchantName: 'divergente'}});
    assert.equal(replay.body.error?.message, 'card_receipt_replay_conflict');
    const edit = {purchaseId: record.receipt.id, sharedWalletId: shared ? walletId : null,
      mode: 'metadata', expectedTransactionId: record.tx.id,
      edits: [{itemId: 'item', expected: request.receipt.items[0], changes: {name: 'Café moído'}}]};
    assert.equal((await call('mutatePurchaseItems', actor, edit)).status, 200);
    assert.equal((await record.tx.get()).data().items[0].name, 'Café moído');
    assert.equal((await record.receipt.get()).data().items[0].name, 'Café moído');
    assert.equal((await call(name, actor, request)).body.result.idempotent, true);
    const base = (await card.get()).data().balanceAmount;
    const limit = (await card.get()).data().usedLimit;
    for (const [id, collision] of [['existing-tx', 'tx'], ['existing-op', 'op']]) {
      const request = command(id);
      const record = refs(id);
      await record[collision].set(collision === 'tx' ? {id, value: -1} : {state: 'applied'});
      assert.equal((await call(name, actor, request)).status, 403);
      for (const key of ['charge', 'receipt', 'proof']) assert.equal((await record[key].get()).exists, false);
      assert.equal((await record[collision === 'tx' ? 'op' : 'tx'].get()).exists, false);
    }
    const ambiguousId = 'alternate-op';
    const alternateKind = shared ? 'card-purchase' : 'balance-card-purchase';
    await db.doc(`financialOperations/${f.cardId}:${ambiguousId}:${alternateKind}:v1`).set({state: 'applied'});
    const ambiguous = await call(name, actor, command(ambiguousId));
    assert.equal(ambiguous.body.error?.message, 'card_receipt_operation_ambiguous');
    for (const ref of Object.values(refs(ambiguousId))) assert.equal((await ref.get()).exists, false);
    const invalid = command('invalid');
    const rejected = await call(name, actor, {...invalid, receipt: {...invalid.receipt, total: 26}});
    assert.equal(rejected.body.error?.message, 'card_receipt_context_inconsistent');
    for (const ref of Object.values(refs('invalid'))) assert.equal((await ref.get()).exists, false);
    assert.equal((await card.get()).data().balanceAmount, base);
    assert.equal((await card.get()).data().usedLimit, limit);
    const legacy = command('legacy-no-proof');
    const {receipt: ignoredReceipt, ...withoutReceipt} = legacy;
    const legacyRefs = refs('legacy-no-proof');
    assert.equal((await call(name, actor, withoutReceipt)).status, 200);
    assert.equal((await legacyRefs.proof.get()).exists, false);
    assert.equal((await call(name, actor, legacy)).body.error?.message, 'card_receipt_replay_conflict');
    assert.equal((await legacyRefs.receipt.get()).exists, false);
    assert.equal((await legacyRefs.proof.get()).exists, false);
    const raceRefs = refs('race');
    const [race] = await Promise.all([call(name, actor, command('race')),
      db.doc(`personalFinancialResets/${f.owner.uid}`).set({status: 'running'})]);
    assert.ok([200, 403].includes(race.status), JSON.stringify(race.body));
    if (race.status === 403) assert.equal(race.body.error.message, 'personal_financial_reset_in_progress');
    for (const ref of Object.values(raceRefs)) assert.equal((await ref.get()).exists, race.status === 200);
    assert.equal((await call(name, actor, command('blocked'))).body.error?.message, 'personal_financial_reset_in_progress');
    for (const ref of Object.values(refs('blocked'))) assert.equal((await ref.get()).exists, false);
  });
}

test('owner and authorized member can create one credit charge/invoice with distinct card user and payer', async () => {
  const f = await fixture(); const id = 'credit-member';
  const first = await call('registerCreditCardPurchase', f.member, {cardId: f.cardId, transactionWalletId: f.walletId, transaction: purchase({id, walletId: f.walletId, cardId: f.cardId, ownerId: f.owner.uid})});
  const retry = await call('registerCreditCardPurchase', f.member, {cardId: f.cardId, transactionWalletId: f.walletId, transaction: purchase({id, walletId: f.walletId, cardId: f.cardId, ownerId: f.owner.uid})});
  assert.equal(first.status, 200, JSON.stringify(first.body)); assert.equal(retry.status, 200, JSON.stringify(retry.body));
  const saved = (await db.doc(`wallets/${f.walletId}/transactions/${id}`).get()).data();
  assert.equal(saved.cardUsedByMemberId, f.member.uid); assert.equal(saved.paidByMemberId, f.owner.uid); assert.equal(saved.responsibilityStatus, 'pendingOwnerDefinition'); assert.deepEqual(saved.memberShares, {});
  assert.equal((await db.doc(`creditCards/${f.cardId}/charges/${id}`).get()).exists, true);
  assert.equal((await db.collection(`creditCards/${f.cardId}/charges`).get()).size, 1);
  const creditOperation = await db.doc(`financialOperations/${f.cardId}:${id}:card-purchase:v1`).get();
  assert.equal(creditOperation.data().transactionPath, `wallets/${f.walletId}/transactions/${id}`);
  assert.equal((await db.doc(`creditCards/${f.cardId}/invoices/2026-11`).get()).data().total, 100);
});

test('private card purchase locators use the actor path and reject an unproven global wallet', async () => {
  for (const modality of ['credit', 'balance']) {
    const f = await fixture({modality});
    const name = modality === 'credit' ? 'registerCreditCardPurchase' : 'registerBalanceCardPurchase';
    const suffix = modality === 'credit' ? 'card-purchase' : 'balance-card-purchase';
    const status = modality === 'credit' ? 'invoice' : 'settled';
    const id = `private-${modality}`;
    const unknown = `unknown-${f.owner.uid}`;
    await Promise.all([
      db.doc(`wallets/${unknown}`).set({balance: 500}),
      db.doc(`users/${f.owner.uid}/wallets/principal`).set({balance: 500}),
      db.doc(`creditCards/${f.cardId}`).update({sharedWithHousehold: false}),
    ]);
    const payload = walletId => ({cardId: f.cardId, transactionWalletId: walletId,
      transaction: purchase({id, walletId, cardId: f.cardId, ownerId: f.owner.uid, status})});
    assert.equal((await call(name, f.owner, payload(unknown))).status, 403);
    assert.equal((await db.doc(`wallets/${unknown}/transactions/${id}`).get()).exists, false);
    const accepted = await call(name, f.owner, payload('principal'));
    assert.equal(accepted.status, 200, JSON.stringify(accepted.body));
    const operation = db.doc(`financialOperations/${f.cardId}:${id}:${suffix}:v1`);
    const before = (await operation.get()).data();
    assert.equal(before.transactionPath, `users/${f.owner.uid}/transactions/${id}`);
    assert.equal((await call(name, f.owner, payload('principal'))).status, 200);
    assert.deepEqual((await operation.get()).data(), before);
  }
});

test('card purchase history returns only proved links and rejects stale membership', async () => {
  const f = await fixture();
  const id = 'proven-history';
  const request = {cardId: f.cardId, transactionWalletId: f.walletId,
    transaction: purchase({id, walletId: f.walletId, cardId: f.cardId, ownerId: f.owner.uid})};
  assert.equal((await call('registerCreditCardPurchase', f.member, request)).status, 200);
  const charges = db.collection(`creditCards/${f.cardId}/charges`);
  await Promise.all([
    charges.doc('legacy-missing').set({transactionId: 'legacy-missing'}),
    charges.doc('legacy-ambiguous').set({transactionId: 'legacy-ambiguous'}),
    db.doc(`financialOperations/${f.cardId}:legacy-ambiguous:card-purchase:v1`).set({
      cardId: f.cardId, transactionId: 'legacy-ambiguous',
      transactionPath: `users/${f.stranger.uid}/transactions/wrong-id`,
    }),
    db.doc(`users/${f.stranger.uid}/transactions/legacy-missing`).set({paymentSourceId: f.cardId}),
  ]);
  const name = 'getCardPurchaseHistory';
  const data = {cardId: f.cardId};
  assert.equal((await call(name, f.member, data)).status, 403);
  const result = await call(name, f.owner, data);
  assert.equal(result.status, 200, JSON.stringify(result.body));
  assert.deepEqual(result.body.result.transactions.map(transaction => transaction.id), [id]);
  assert.deepEqual(result.body.result.links.map(link => link.status).sort(), ['absent', 'ambiguous', 'proven']);
  const firstPage = await call(name, f.owner, {...data, pageSize: 1});
  assert.equal(firstPage.status, 200);
  assert.equal(firstPage.body.result.links.length, 1);
  assert.ok(firstPage.body.result.nextAfterChargeId);
  assert.equal((await call(name, f.stranger, data)).status, 403);
  await db.doc(`wallets/${f.walletId}`).update({memberIds: [f.owner.uid]});
  assert.equal((await call(name, f.member, data)).status, 403);
  assert.equal((await call(name, f.member, {
    ...data, pageSize: 1, afterChargeId: firstPage.body.result.nextAfterChargeId,
  })).status, 403);
  const owner = await call(name, f.owner, {...data, invoiceId: '2026-11'});
  assert.equal(owner.status, 200);
  assert.deepEqual(owner.body.result.transactions.map(transaction => transaction.id), [id]);
  assert.equal((await charges.get()).size, 3);
});

test('rejects unapproved or revoked member before a credit purchase is persisted', async () => {
  const f = await fixture(); const denied = purchase({id: 'denied', walletId: f.walletId, cardId: f.cardId, ownerId: f.owner.uid});
  assert.notEqual((await call('registerCreditCardPurchase', f.stranger, {cardId: f.cardId, transactionWalletId: f.walletId, transaction: denied})).status, 200);
  await db.doc(`creditCardAccess/${f.member.uid}/cards/${f.cardId}`).update({status: 'revoked'});
  assert.notEqual((await call('registerCreditCardPurchase', f.member, {cardId: f.cardId, transactionWalletId: f.walletId, transaction: {...denied, id: 'revoked'}})).status, 200);
  assert.equal((await db.collection(`creditCards/${f.cardId}/charges`).get()).size, 0);
});

test('validates owner-defined shares in cents and preserves one balance-card charge without invoice', async () => {
  const f = await fixture({modality: 'balance'}); const id = 'balance-owner';
  const invalid = await call('registerBalanceCardPurchase', f.owner, {cardId: f.cardId, transactionWalletId: f.walletId, transaction: purchase({id: 'invalid', walletId: f.walletId, cardId: f.cardId, ownerId: f.owner.uid, status: 'settled', shares: {[f.owner.uid]: 30, [f.member.uid]: 69.99}})});
  assert.notEqual(invalid.status, 200);
  const accepted = await call('registerBalanceCardPurchase', f.owner, {cardId: f.cardId, transactionWalletId: f.walletId, transaction: purchase({id, walletId: f.walletId, cardId: f.cardId, ownerId: f.owner.uid, status: 'settled', shares: {[f.owner.uid]: 30, [f.member.uid]: 70}})});
  assert.equal(accepted.status, 200, JSON.stringify(accepted.body));
  const reconciliationId = accepted.body.result.reconciliationId;
  assert.equal(accepted.body.result.reconciliationStatus, 'pending');
  assert.equal((await db.doc(`settlementReconciliations/${reconciliationId}`).get()).data().graphRevision, 1);
  assert.equal((await db.doc(`wallets/${f.walletId}`).get()).data().pendingSettlementReconciliationId, reconciliationId);
  assert.equal((await db.doc(`creditCards/${f.cardId}`).get()).data().balanceAmount, 400);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices`).get()).size, 0);
  const saved = (await db.doc(`wallets/${f.walletId}/transactions/${id}`).get()).data();
  assert.equal(saved.responsibilityStatus, 'defined'); assert.deepEqual(saved.memberShares, {[f.owner.uid]: 30, [f.member.uid]: 70});
  const balanceOperation = await db.doc(`financialOperations/${f.cardId}:${id}:balance-card-purchase:v1`).get();
  assert.equal(balanceOperation.data().transactionPath, `wallets/${f.walletId}/transactions/${id}`);
  const replay = await call('registerBalanceCardPurchase', f.owner, {cardId: f.cardId,
    transactionWalletId: f.walletId, transaction: purchase({id, walletId: f.walletId,
      cardId: f.cardId, ownerId: f.owner.uid, status: 'settled',
      shares: {[f.owner.uid]: 30, [f.member.uid]: 70}})});
  assert.equal(replay.status, 200, JSON.stringify(replay.body));
  assert.equal(replay.body.result.idempotent, true);
  const projection = await call('reconcileSharedSettlementSource', f.owner, {
    walletId: f.walletId, sourceKind: 'balance-card-purchase', sourceKey: `${f.cardId}:${id}`});
  assert.equal(projection.status, 200, JSON.stringify(projection.body));
  assert.equal(projection.body.result.status, 'applied');
  const settlements = await db.collection(`wallets/${f.walletId}/settlements`).get();
  assert.equal(settlements.size, 1);
  assert.equal(settlements.docs[0].data().amountCents, 7000);
  assert.equal((await db.doc(`creditCards/${f.cardId}`).get()).data().balanceAmount, 400);
});

test('only owner defines pending responsibilities, with revision and command idempotency', async () => {
  const f = await fixture(); const id = `define-shares-${crypto.randomUUID()}`;
  assert.equal((await call('registerCreditCardPurchase', f.member, {cardId: f.cardId, transactionWalletId: f.walletId, transaction: purchase({id, walletId: f.walletId, cardId: f.cardId, ownerId: f.owner.uid})})).status, 200);
  const payload = {cardId: f.cardId, transactionWalletId: f.walletId, transactionId: id, commandId: `${f.cardId}-define-1`, expectedRevision: 0, reason: 'Responsabilidade conferida', memberShares: {[f.owner.uid]: 25, [f.member.uid]: 75}};
  assert.notEqual(await callUnauthenticated('defineCardPurchaseResponsibilities', payload), 200);
  assert.notEqual((await call('defineCardPurchaseResponsibilities', f.stranger, payload)).status, 200);
  assert.notEqual((await call('defineCardPurchaseResponsibilities', f.member, payload)).status, 200);
  await discardCallableResponse('defineCardPurchaseResponsibilities', f.owner, payload);
  const retry = await call('defineCardPurchaseResponsibilities', f.owner, payload);
  assert.equal(retry.status, 200, JSON.stringify(retry.body)); assert.equal(retry.body.result.idempotent, true);
  assert.equal(retry.body.result.reconciliationStatus, 'pending');
  const reconciliationId = retry.body.result.reconciliationId;
  assert.equal((await db.doc(`settlementReconciliations/${reconciliationId}`).get()).data().graphRevision, 1);
  const divergent = await call('defineCardPurchaseResponsibilities', f.owner,
    {...payload, memberShares: {[f.owner.uid]: 50, [f.member.uid]: 50}});
  assert.notEqual(divergent.status, 200);
  const divergentRevision = await call('defineCardPurchaseResponsibilities', f.owner,
    {...payload, expectedRevision: 1});
  assert.notEqual(divergentRevision.status, 200);
  const saved = (await db.doc(`wallets/${f.walletId}/transactions/${id}`).get()).data();
  assert.equal(saved.financialRevision, 1); assert.equal(saved.responsibilityDefinedByMemberId, f.owner.uid); assert.deepEqual(saved.memberShares, {[f.owner.uid]: 25, [f.member.uid]: 75});
  assert.equal((await db.doc(`financialOperations/${id}:card-responsibility:1`).get()).data().reason, 'Responsabilidade conferida');
  const projection = await call('reconcileSettlementAmendment', f.owner, {reconciliationId});
  assert.equal(projection.status, 200, JSON.stringify(projection.body));
  assert.equal(projection.body.result.reconciliation.status, 'applied');
  const settlements = await db.collection(`wallets/${f.walletId}/settlements`).get();
  assert.equal(settlements.size, 1);
  assert.equal(settlements.docs[0].data().amountCents, 7500);
  assert.equal((await db.collection(`creditCards/${f.cardId}/charges`).get()).size, 1);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices`).get()).size, 1);
});

test('shared credit purchase recovers a discarded response without a second charge or invoice', async () => {
  const f = await fixture();
  const id = `credit-recovery-${crypto.randomUUID()}`;
  const payload = {cardId: f.cardId, transactionWalletId: f.walletId,
    transaction: purchase({id, walletId: f.walletId, cardId: f.cardId,
      ownerId: f.owner.uid, shares: {[f.owner.uid]: 40, [f.member.uid]: 60}})};
  assert.notEqual(await callUnauthenticated('registerCreditCardPurchase', payload), 200);
  assert.notEqual((await call('registerCreditCardPurchase', f.stranger, payload)).status, 200);
  assert.equal((await db.collection(`creditCards/${f.cardId}/charges`).get()).size, 0);
  await discardCallableResponse('registerCreditCardPurchase', f.owner, payload);
  const transaction = (await db.doc(`wallets/${f.walletId}/transactions/${id}`).get()).data();
  assert.equal(transaction.id, id);
  assert.deepEqual(transaction.memberShares, {[f.owner.uid]: 40, [f.member.uid]: 60});
  const pendingId = (await db.doc(`wallets/${f.walletId}`).get()).data().pendingSettlementReconciliationId;
  const pending = (await db.doc(`settlementReconciliations/${pendingId}`).get()).data();
  assert.equal(pending.status, 'pending');
  assert.equal(pending.graphRevision, 1);
  const replay = await call('registerCreditCardPurchase', f.owner, payload);
  assert.equal(replay.status, 200, JSON.stringify(replay.body));
  assert.equal(replay.body.result.idempotent, true);
  const projection = await call('reconcileSharedSettlementSource', f.owner, {
    walletId: f.walletId, sourceKind: 'credit-card-purchase', sourceKey: `${f.cardId}:${id}`});
  assert.equal(projection.status, 200, JSON.stringify(projection.body));
  assert.equal(projection.body.result.status, 'applied');
  assert.equal((await db.collection(`creditCards/${f.cardId}/charges`).get()).size, 1);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices`).get()).size, 1);
  assert.equal((await db.collection(`wallets/${f.walletId}/settlements`).get()).size, 1);
  assert.equal((await db.doc(`creditCards/${f.cardId}`).get()).data().usedLimit, 100);
  assert.notEqual((await call('registerCreditCardPurchase', f.member, payload)).status, 200);
  assert.equal((await call('registerCreditCardPurchase', f.owner,
    {...payload, transaction: {...payload.transaction, value: 101}})).status !== 200, true);
  await db.doc(`wallets/${f.walletId}`).update({memberIds: [f.owner.uid]});
  const removedAttempt = {...payload, transaction: {...payload.transaction,
    id: `removed-${crypto.randomUUID()}`, memberShares: {}, splitType: 'none'}};
  assert.notEqual((await call('registerCreditCardPurchase', f.member, removedAttempt)).status, 200);
  assert.equal((await db.collection(`creditCards/${f.cardId}/charges`).get()).size, 1);
  assert.equal((await db.collection(`creditCards/${f.cardId}/invoices`).get()).size, 1);
});
