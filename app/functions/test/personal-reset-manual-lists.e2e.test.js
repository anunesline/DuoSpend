// A02 — backend personal reset v5 (approved 2026-12-15): the caller's Solo
// lists, items and manual purchase history are removed only when nothing has
// a financial link; financial and shared data are always preserved.
// Run only in the isolated demo emulator (firebase.baseline.json):
//   node firestore-security-tests/node_modules/firebase-tools/lib/bin/firebase.js emulators:exec
//     --only auth,firestore,functions --config firebase.baseline.json --project demo-orbit-security
//     "node --test functions/test/personal-reset-manual-lists.e2e.test.js"
const test = require('node:test');
const assert = require('node:assert/strict');
const admin = require('firebase-admin');
const {execFile} = require('node:child_process');
const {promisify} = require('node:util');
const path = require('node:path');

const project = 'demo-orbit-security';
assert.equal(process.env.GCLOUD_PROJECT, project);
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, '127.0.0.1:9099');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
if (!admin.apps.length) admin.initializeApp({projectId: project});
const db = admin.firestore();
const VERSION = 'solo-manual-lists-history-v5';
const NAME = 'stepPersonalResetPilot';

async function actor() {
  const email = `reset-v5-${crypto.randomUUID()}@example.test`;
  const password = 'OrbitTest123!';
  const {uid} = await admin.auth().createUser({email, password});
  const login = await fetch('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo', {
    method: 'POST', headers: {'content-type': 'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  assert.ok(login.ok);
  const {idToken} = await login.json();
  const call = async (name, data, token = idToken) => {
    const response = await fetch(`http://127.0.0.1:5001/${project}/us-central1/${name}`, {
      method: 'POST',
      headers: {'content-type': 'application/json', ...(token ? {authorization: `Bearer ${token}`} : {})},
      body: JSON.stringify({data}),
    });
    return {status: response.status, body: await response.json()};
  };
  return {uid, call};
}

const T0 = '2026-12-01T10:00:00.000Z';
const T1 = '2026-12-02T10:00:00.000Z';
const list = (id, scopeId, overrides = {}) => ({id, scopeId, name: 'Mercado', type: 'shopping', status: 'active',
  createdAt: T0, updatedAt: T0, financialReferenceId: null, clientBuild: 2, ...overrides});
const item = (id, listId, scopeId, createdBy, overrides = {}) => ({id, listId, scopeId, displayName: 'Leite',
  identityKey: 'leite', status: 'pending', createdAt: T0, createdBy, updatedAt: T0, completedAt: null,
  completedBy: null, quantity: 1, unit: 'un', productId: null, financialReferenceId: null, clientBuild: 2, ...overrides});
const purchase = (id, itemId, listId, scopeId, purchasedBy, overrides = {}) => ({id, itemId, listId, scopeId,
  displayName: 'Leite', identityKey: 'leite', purchasedAt: T1, purchasedBy, source: null,
  sourceReferenceId: null, clientBuild: 2, ...overrides});

async function snapshotOf(refs) {
  return Promise.all(refs.map(async ref => {
    const snapshot = await ref.get();
    return snapshot.exists ? snapshot.data() : null;
  }));
}

async function runToEnd(user, commandId) {
  const results = [];
  for (let i = 0; i < 60; i++) {
    const response = await user.call(NAME, {commandId, version: VERSION});
    assert.equal(response.status, 200, JSON.stringify(response.body));
    results.push(response.body.result);
    if (['completed', 'rejected'].includes(response.body.result.status)) return results;
  }
  throw new Error('reset did not finish');
}

// Alice: two manual Solo lists (one empty), items, a purchase and its
// reversal, a second purchase. Preserved: shared list/items/history (some
// authored by Alice) and Bob's Solo list.
async function fixture(label) {
  const [alice, bob] = await Promise.all([actor(), actor()]);
  const solo = `user:${alice.uid}`;
  const bobScope = `user:${bob.uid}`;
  const shared = `household:${[alice.uid, bob.uid].sort().join('|')}`;
  const k = suffix => `${alice.uid}-${label}-${suffix}`;
  const b = suffix => `${bob.uid}-${label}-${suffix}`;
  const ref = (collection, id) => db.doc(`${collection}/${id}`);
  const owned = [
    [ref('household_lists', k('shopping')), list(k('shopping'), solo)],
    [ref('household_lists', k('general')), list(k('general'), solo, {type: 'general', status: 'archived'})],
    [ref('household_list_items', k('milk')), item(k('milk'), k('shopping'), solo, alice.uid)],
    [ref('household_list_items', k('bread')), item(k('bread'), k('shopping'), solo, alice.uid, {
      status: 'purchased', completedAt: T1, completedBy: alice.uid})],
    [ref('household_list_purchase_events', k('p1')), purchase(k('p1'), k('milk'), k('shopping'), solo, alice.uid)],
    [ref('household_list_purchase_events', `reverted_${k('p1')}`), purchase(`reverted_${k('p1')}`, k('milk'),
      k('shopping'), solo, alice.uid, {source: 'reverted', revertsEventId: k('p1')})],
    [ref('household_list_purchase_events', k('p2')), purchase(k('p2'), k('bread'), k('shopping'), solo, alice.uid)],
  ];
  const preserved = [
    [ref('household_lists', k('shared')), list(k('shared'), shared)],
    [ref('household_list_items', k('shared-item')), item(k('shared-item'), k('shared'), shared, alice.uid)],
    [ref('household_list_purchase_events', k('shared-p')), purchase(k('shared-p'), k('shared-item'), k('shared'),
      shared, alice.uid)],
    [ref('household_lists', b('bob')), list(b('bob'), bobScope)],
    [ref('household_list_items', b('bob-item')), item(b('bob-item'), b('bob'), bobScope, bob.uid)],
    [ref(`households`, shared), {id: shared, status: 'active', memberIds: [alice.uid, bob.uid].sort()}],
  ];
  await Promise.all([...owned, ...preserved].map(([docRef, data]) => docRef.set(data)));
  return {alice, bob, solo, shared, k, ref, owned, preserved};
}

test('RESET-M1 manual Solo lists, items and purchase history are removed in a safe order', async () => {
  const {alice, owned, preserved} = await fixture('m1');
  const before = await snapshotOf(preserved.map(([docRef]) => docRef));
  const results = await runToEnd(alice, 'm1');
  assert.equal(results.at(-1).status, 'completed', JSON.stringify(results.at(-1)));
  for (const [docRef] of owned) assert.equal((await docRef.get()).exists, false, docRef.path);
  assert.deepEqual(await snapshotOf(preserved.map(([docRef]) => docRef)), before);
  const journal = (await db.doc(`personalFinancialResets/${alice.uid}/commands/m1`).get()).data();
  const kinds = journal.plan.map(entry => entry.kind);
  assert.equal(kinds.length, owned.length);
  // History first, then items, then lists: no step leaves a dangling child.
  assert.ok(kinds.lastIndexOf('purchaseEvent') < kinds.indexOf('listItem'));
  assert.ok(kinds.lastIndexOf('listItem') < kinds.indexOf('list'));
  assert.ok(journal.plan.filter(entry => entry.kind === 'purchaseEvent').every(entry => entry.itemId && entry.listId));
  assert.equal((await db.doc(`personalFinancialResets/${alice.uid}`).get()).data().outcome, 'applied');
});

test('RESET-M2 any financial link refuses the whole reset before the first deletion', async () => {
  for (const variant of ['item-reference', 'event-source', 'event-reference', 'list-reference']) {
    const {alice, solo, k, ref, owned} = await fixture(`m2-${variant}`);
    if (variant === 'item-reference') {
      await ref('household_list_items', k('bread')).update({financialReferenceId: 'tx-1:line-1'});
    } else if (variant === 'event-source') {
      await ref('household_list_purchase_events', k('fin')).set(purchase(k('fin'), k('bread'), k('shopping'), solo,
        alice.uid, {source: 'financialTransaction', sourceReferenceId: 'tx-1:line-1'}));
    } else if (variant === 'event-reference') {
      await ref('household_list_purchase_events', k('p2')).update({sourceReferenceId: 'tx-2:line-1'});
    } else {
      await ref('household_lists', k('general')).update({financialReferenceId: 'tx-3'});
    }
    const before = await snapshotOf(owned.map(([docRef]) => docRef));
    const results = await runToEnd(alice, `m2-${variant}`);
    assert.equal(results.at(-1).status, 'rejected', variant);
    assert.equal(results.at(-1).reason, 'solo_financial_link_found', variant);
    assert.equal(results.at(-1).cursor, 0, variant);
    assert.deepEqual(await snapshotOf(owned.map(([docRef]) => docRef)), before, variant);
  }
});

test('RESET-M3 items or history by someone else in the Solo scope are inconclusive', async () => {
  for (const variant of ['item-author', 'item-completer', 'event-buyer']) {
    const {alice, bob, k, ref, owned} = await fixture(`m3-${variant}`);
    if (variant === 'item-author') await ref('household_list_items', k('milk')).update({createdBy: bob.uid});
    if (variant === 'item-completer') await ref('household_list_items', k('bread')).update({completedBy: bob.uid});
    if (variant === 'event-buyer') await ref('household_list_purchase_events', k('p2')).update({purchasedBy: bob.uid});
    const results = await runToEnd(alice, `m3-${variant}`);
    assert.equal(results.at(-1).status, 'rejected', variant);
    assert.equal(results.at(-1).reason, 'solo_independence_unverified', variant);
    for (const [docRef] of owned) assert.equal((await docRef.get()).exists, true, `${variant} ${docRef.path}`);
  }
});

test('RESET-M4 references from outside the plan are dependencies', async () => {
  for (const variant of ['shared-item-in-solo-list', 'reversal-of-kept-purchase', 'task-linked-to-list']) {
    const {alice, solo, shared, k, ref, owned} = await fixture(`m4-${variant}`);
    if (variant === 'shared-item-in-solo-list') {
      await ref('household_list_items', k('foreign')).set(item(k('foreign'), k('shopping'), shared, alice.uid));
    } else if (variant === 'reversal-of-kept-purchase') {
      // A Solo reversal of a purchase in the shared history: deleting the
      // reversal alone would revive that shared purchase.
      await ref('household_list_purchase_events', `reverted_${k('shared-p')}`).set(purchase(`reverted_${k('shared-p')}`,
        k('milk'), k('shopping'), solo, alice.uid, {source: 'reverted', revertsEventId: k('shared-p')}));
    } else {
      await ref('household_tasks', k('linked-task')).set({id: k('linked-task'), scopeId: shared, scope: 'shared',
        title: 'Comprar', status: 'pending', listId: k('shopping'), createdAt: T0, updatedAt: T0});
    }
    const results = await runToEnd(alice, `m4-${variant}`);
    assert.equal(results.at(-1).status, 'rejected', variant);
    assert.equal(results.at(-1).reason, 'solo_dependency_found', variant);
    for (const [docRef] of owned) assert.equal((await docRef.get()).exists, true, `${variant} ${docRef.path}`);
  }
});

test('RESET-M5 couple: each reset removes only its own Solo lists; shared lists stay', async () => {
  const {alice, bob, owned, preserved} = await fixture('m5');
  const [sharedList, sharedItem, sharedEvent, bobList, bobItem] = preserved;
  const sharedBefore = await snapshotOf([sharedList[0], sharedItem[0], sharedEvent[0]]);
  assert.equal((await runToEnd(alice, 'm5-alice')).at(-1).status, 'completed');
  assert.equal((await bobList[0].get()).exists, true);
  assert.equal((await runToEnd(bob, 'm5-bob')).at(-1).status, 'completed');
  assert.equal((await bobList[0].get()).exists, false);
  assert.equal((await bobItem[0].get()).exists, false);
  for (const [docRef] of owned) assert.equal((await docRef.get()).exists, false);
  assert.deepEqual(await snapshotOf([sharedList[0], sharedItem[0], sharedEvent[0]]), sharedBefore);
});

test('RESET-M6 unauthenticated, forged and unknown commands are denied', async () => {
  const {alice, bob, owned} = await fixture('m6');
  const anonymous = await alice.call(NAME, {commandId: 'm6', version: VERSION}, null);
  assert.equal(anonymous.status, 403);
  assert.equal(anonymous.body.error.message, 'Authentication is required.');
  assert.equal((await alice.call(NAME, {commandId: 'm6', version: VERSION, uid: bob.uid})).body.error.message,
    'personal_reset_command_invalid');
  assert.equal((await alice.call(NAME, {commandId: 'm6', version: 'solo-everything-v9'})).body.error.message,
    'personal_reset_command_invalid');
  for (const [docRef] of owned) assert.equal((await docRef.get()).exists, true);
});

test('RESET-M7 an interrupted v5 command resumes idempotently across processes', async () => {
  const {alice, owned, preserved} = await fixture('m7');
  const commandId = 'm7-resume';
  const step = async () => {
    const response = await alice.call(NAME, {commandId, version: VERSION});
    assert.equal(response.status, 200, JSON.stringify(response.body));
    return response.body.result;
  };
  const dieAfterStep = async () => {
    const child = `const admin = require('firebase-admin');
      admin.initializeApp({projectId:'demo-orbit-security'});
      require('./personal-reset-pilot').stepPersonalReset(admin.firestore(),process.argv[1],
        {commandId:process.argv[2], version:process.argv[3]}).then(() => process.exit(77), err => {
        console.error(err.message); process.exit(1);
      });`;
    await assert.rejects(promisify(execFile)(process.execPath, ['-e', child, alice.uid, commandId, VERSION], {
      cwd: path.join(__dirname, '..'), env: {...process.env, FUNCTIONS_EMULATOR: 'true'}, timeout: 15000,
    }), error => error.code === 77);
  };
  assert.equal((await step()).status, 'preflight');
  await dieAfterStep();
  const journal = db.doc(`personalFinancialResets/${alice.uid}/commands/${commandId}`);
  assert.equal((await journal.get()).data().status, 'planned');
  await dieAfterStep();
  assert.equal((await journal.get()).data().cursor, 2);
  const both = await Promise.all([step(), step()]);
  assert.ok(both.every(result => ['planned', 'completed'].includes(result.status)));
  let last;
  for (let i = 0; i < 10 && last?.status !== 'completed'; i++) last = await step();
  assert.equal(last.status, 'completed');
  assert.equal((await journal.get()).data().cursor, owned.length);
  for (const [docRef] of owned) assert.equal((await docRef.get()).exists, false);
  for (const [docRef] of preserved) assert.equal((await docRef.get()).exists, true);
  assert.equal((await step()).status, 'completed');
});
