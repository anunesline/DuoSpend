// A02 — backend personal reset v4: the caller's own Solo data, including the
// Solo reopen history (household_task_events), is removed; shared (Nós)
// history and other members' data are never touched.
// Run only in the isolated demo emulator (firebase.baseline.json):
//   node firestore-security-tests/node_modules/firebase-tools/lib/bin/firebase.js emulators:exec
//     --only auth,firestore,functions --config firebase.baseline.json --project demo-orbit-security
//     "node --test functions/test/personal-reset-history.e2e.test.js"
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
const VERSION = 'solo-tasks-routines-lists-history-v4';
const NAME = 'stepPersonalResetPilot';

async function actor() {
  const email = `reset-${crypto.randomUUID()}@example.test`;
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
  return {uid, call, idToken};
}

const T0 = '2026-12-01T10:00:00.000Z';
const T1 = '2026-12-02T10:00:00.000Z';
const T2 = '2026-12-03T10:00:00.000Z';

// Shapes written by the 1B app.
const task = (id, scopeId, overrides = {}) => ({
  id, scopeId, scope: scopeId.startsWith('user:') ? 'personal' : 'shared', title: 'Synthetic task',
  notes: null, assigneeId: null, status: 'pending', dueAt: null, repeatEveryDays: null,
  createdAt: T0, updatedAt: T2, completedAt: null, completedByUserId: null, listId: null,
  taskCategory: null, reminderMinutesBefore: null, lastRemindedAt: null, lastRemindedByUserId: null,
  markedOverdueAt: null, routineId: null, routineStepIndex: null, previousTaskId: null,
  reopenCount: 0, reopenedAt: null, reopenedByUserId: null, clientBuild: 2, ...overrides,
});
const reopenEvent = (taskId, scopeId, sequence, actorUserId, previousCompletedByUserId, overrides = {}) => ({
  id: `reopen_${taskId}_${sequence}`, taskId, scopeId, type: 'reopened', sequence,
  previousCompletedAt: T1, previousCompletedByUserId, actorUserId, createdAt: T2, clientBuild: 2, ...overrides,
});

async function seed(entries) {
  await Promise.all(entries.map(([ref, data]) => ref.set(data)));
}

async function snapshotOf(refs) {
  return Promise.all(refs.map(async ref => {
    const snapshot = await ref.get();
    return snapshot.exists ? snapshot.data() : null;
  }));
}

async function runToEnd(user, commandId) {
  const results = [];
  for (let i = 0; i < 40; i++) {
    const response = await user.call(NAME, {commandId, version: VERSION});
    assert.equal(response.status, 200, JSON.stringify(response.body));
    results.push(response.body.result);
    if (['completed', 'rejected'].includes(response.body.result.status)) return results;
  }
  throw new Error('reset did not finish');
}

// Couple with Solo and shared data, including reopen history on both sides.
async function coupleFixture(label) {
  const [alice, bob] = await Promise.all([actor(), actor()]);
  const aliceScope = `user:${alice.uid}`;
  const bobScope = `user:${bob.uid}`;
  const shared = `household:${[alice.uid, bob.uid].sort().join('|')}`;
  const ref = (collection, id) => db.doc(`${collection}/${alice.uid}-${label}-${id}`);
  const bobRef = (collection, id) => db.doc(`${collection}/${bob.uid}-${label}-${id}`);
  const soloTask = ref('household_tasks', 'solo');
  const soloRoutine = ref('household_routines', 'routine');
  const soloList = ref('household_lists', 'list');
  const sharedTask = ref('household_tasks', 'shared');
  const bobTask = bobRef('household_tasks', 'bob');
  const aliceOwned = [
    [soloTask, task(soloTask.id, aliceScope, {
      reopenCount: 2, reopenedAt: T2, reopenedByUserId: alice.uid,
    })],
    [db.doc(`household_task_events/reopen_${soloTask.id}_1`), reopenEvent(soloTask.id, aliceScope, 1, alice.uid, alice.uid)],
    [db.doc(`household_task_events/reopen_${soloTask.id}_2`), reopenEvent(soloTask.id, aliceScope, 2, alice.uid, null)],
    // History of an own Solo task that was already deleted.
    [db.doc(`household_task_events/reopen_${alice.uid}-${label}-gone_1`),
      reopenEvent(`${alice.uid}-${label}-gone`, aliceScope, 1, alice.uid, alice.uid)],
    [soloRoutine, {id: soloRoutine.id, scopeId: aliceScope, name: 'Routine', repeatEveryDays: null,
      steps: [{title: 'Step', notes: null, delayMinutes: 0, assigneeId: alice.uid}],
      createdAt: T0, updatedAt: T0, clientBuild: 2}],
    [soloList, {id: soloList.id, scopeId: aliceScope, name: 'Empty', type: 'general', status: 'active',
      createdAt: T0, updatedAt: T0, financialReferenceId: null, clientBuild: 2}],
  ];
  const preserved = [
    // Shared task reopened BY ALICE: its history belongs to the household.
    [sharedTask, task(sharedTask.id, shared, {reopenCount: 1, reopenedAt: T2, reopenedByUserId: alice.uid})],
    [db.doc(`household_task_events/reopen_${sharedTask.id}_1`), reopenEvent(sharedTask.id, shared, 1, alice.uid, bob.uid)],
    [bobTask, task(bobTask.id, bobScope, {reopenCount: 1, reopenedAt: T2, reopenedByUserId: bob.uid})],
    [db.doc(`household_task_events/reopen_${bobTask.id}_1`), reopenEvent(bobTask.id, bobScope, 1, bob.uid, bob.uid)],
    [db.doc(`households/${shared}`), {id: shared, status: 'active', memberIds: [alice.uid, bob.uid].sort()}],
  ];
  await seed([...aliceOwned, ...preserved]);
  return {alice, bob, aliceScope, shared, soloTask, aliceOwned, preserved, ref};
}

test('RESET-H1 own Solo tasks, reopen history, routine and empty list are removed; shared and partner data stay', async () => {
  const {alice, aliceOwned, preserved} = await coupleFixture('positive');
  const before = await snapshotOf(preserved.map(([ref]) => ref));
  const results = await runToEnd(alice, 'history-positive');
  assert.equal(results.at(-1).status, 'completed', JSON.stringify(results.at(-1)));
  assert.equal(results.find(result => result.status === 'planned')?.planned, aliceOwned.length);
  for (const [ref] of aliceOwned) assert.equal((await ref.get()).exists, false, ref.path);
  assert.deepEqual(await snapshotOf(preserved.map(([ref]) => ref)), before);
  const journal = (await db.doc(`personalFinancialResets/${alice.uid}/commands/history-positive`).get()).data();
  assert.equal(journal.status, 'completed');
  assert.equal(journal.cursor, aliceOwned.length);
  // The plan is auditable: history entries first, each with its task id.
  assert.deepEqual(journal.plan.slice(0, 3).map(entry => entry.kind), ['taskEvent', 'taskEvent', 'taskEvent']);
  assert.ok(journal.plan.filter(entry => entry.kind === 'taskEvent').every(entry => typeof entry.taskId === 'string'));
  assert.equal((await db.doc(`personalFinancialResets/${alice.uid}`).get()).data().outcome, 'applied');
});

test('RESET-H2 couple: Bob resets after Alice and neither touches the other or the shared history', async () => {
  const {alice, bob, aliceOwned, preserved} = await coupleFixture('couple');
  const [sharedTaskEntry, sharedEventEntry, bobTaskEntry, bobEventEntry] = preserved;
  const sharedBefore = await snapshotOf([sharedTaskEntry[0], sharedEventEntry[0]]);
  assert.equal((await runToEnd(alice, 'couple-alice')).at(-1).status, 'completed');
  assert.equal((await bobTaskEntry[0].get()).exists, true);
  assert.equal((await bobEventEntry[0].get()).exists, true);
  assert.equal((await runToEnd(bob, 'couple-bob')).at(-1).status, 'completed');
  assert.equal((await bobTaskEntry[0].get()).exists, false);
  assert.equal((await bobEventEntry[0].get()).exists, false);
  for (const [ref] of aliceOwned) assert.equal((await ref.get()).exists, false);
  // Shared task and its history (reopened by Alice, completed by Bob) remain.
  assert.deepEqual(await snapshotOf([sharedTaskEntry[0], sharedEventEntry[0]]), sharedBefore);
});

test('RESET-H3 history written by someone else in the Solo scope makes the reset refuse before any deletion', async () => {
  const {alice, bob, aliceScope, soloTask, aliceOwned} = await coupleFixture('foreign-actor');
  const forged = db.doc(`household_task_events/reopen_${soloTask.id}_3`);
  await forged.set(reopenEvent(soloTask.id, aliceScope, 3, bob.uid, alice.uid));
  const results = await runToEnd(alice, 'foreign-actor');
  assert.equal(results.at(-1).status, 'rejected');
  assert.equal(results.at(-1).reason, 'solo_independence_unverified');
  assert.equal(results.at(-1).cursor, 0);
  for (const [ref] of aliceOwned) assert.equal((await ref.get()).exists, true, ref.path);
  assert.equal((await forged.get()).exists, true);
  assert.equal((await db.doc(`personalFinancialResets/${alice.uid}`).get()).data().outcome, 'rejected');
});

test('RESET-H4 a Solo task with history in another scope, or Solo history of a kept task, is a dependency', async () => {
  for (const variant of ['cross-scope-history', 'history-of-kept-task']) {
    const {alice, aliceScope, shared, soloTask, aliceOwned, ref} = await coupleFixture(variant);
    if (variant === 'cross-scope-history') {
      await db.doc(`household_task_events/reopen_${soloTask.id}_9`).set(
        reopenEvent(soloTask.id, shared, 9, alice.uid, alice.uid));
    } else {
      // The referenced task exists but is not classified (shared scope).
      const kept = ref('household_tasks', 'kept-shared');
      await kept.set(task(kept.id, shared));
      await db.doc(`household_task_events/reopen_${kept.id}_1`).set(
        reopenEvent(kept.id, aliceScope, 1, alice.uid, alice.uid));
    }
    const results = await runToEnd(alice, variant);
    assert.equal(results.at(-1).status, 'rejected', variant);
    assert.equal(results.at(-1).reason, 'solo_dependency_found', variant);
    for (const [docRef] of aliceOwned) assert.equal((await docRef.get()).exists, true, `${variant} ${docRef.path}`);
  }
});

test('RESET-H5 Solo purchase history is outside the certified scope and refuses the reset', async () => {
  const {alice, aliceScope, aliceOwned} = await coupleFixture('purchases');
  await db.doc(`household_list_purchase_events/${alice.uid}-purchase`).set({
    id: `${alice.uid}-purchase`, itemId: 'i', listId: 'l', scopeId: aliceScope, displayName: 'Leite',
    identityKey: 'leite', purchasedAt: T1, purchasedBy: alice.uid, source: null, sourceReferenceId: null,
  });
  const results = await runToEnd(alice, 'purchases');
  assert.equal(results.at(-1).status, 'rejected');
  assert.equal(results.at(-1).reason, 'unsupported_or_inconclusive_scope');
  for (const [ref] of aliceOwned) assert.equal((await ref.get()).exists, true);
});

test('RESET-H6 unauthenticated and malformed calls are denied; one member cannot drive another member reset', async () => {
  const {alice, bob, aliceOwned} = await coupleFixture('authz');
  const anonymous = await alice.call(NAME, {commandId: 'authz', version: VERSION}, null);
  assert.equal(anonymous.status, 403);
  assert.equal(anonymous.body.error.message, 'Authentication is required.');
  const forgedUid = await alice.call(NAME, {commandId: 'authz', version: VERSION, uid: bob.uid});
  assert.equal(forgedUid.body.error.message, 'personal_reset_command_invalid');
  const unknown = await alice.call(NAME, {commandId: 'authz', version: 'everything-v9'});
  assert.equal(unknown.body.error.message, 'personal_reset_command_invalid');
  // Bob running a command with Alice's command id only resets Bob.
  assert.equal((await runToEnd(bob, 'authz')).at(-1).status, 'completed');
  for (const [ref] of aliceOwned) assert.equal((await ref.get()).exists, true);
  assert.equal((await db.doc(`personalFinancialResets/${alice.uid}`).get()).exists, false);
});

test('RESET-H7 an interrupted v4 command resumes idempotently across processes', async () => {
  const {alice, aliceOwned, preserved, soloTask} = await coupleFixture('resume');
  const commandId = 'history-resume';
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
  const marker = (await db.doc(`personalFinancialResets/${alice.uid}`).get()).data();
  assert.equal(marker.status, 'running');
  await dieAfterStep();
  const journal = db.doc(`personalFinancialResets/${alice.uid}/commands/${commandId}`);
  assert.equal((await journal.get()).data().status, 'planned');
  await dieAfterStep();
  assert.equal((await journal.get()).data().cursor, 2);
  // The first two deletions were history entries of the Solo task.
  assert.equal((await db.doc(`household_task_events/reopen_${soloTask.id}_1`).get()).exists, false);
  assert.equal((await soloTask.get()).exists, true);
  const both = await Promise.all([step(), step()]);
  assert.ok(both.every(result => ['planned', 'completed'].includes(result.status)));
  let last;
  for (let i = 0; i < 10 && last?.status !== 'completed'; i++) last = await step();
  assert.equal(last.status, 'completed');
  assert.equal((await journal.get()).data().cursor, aliceOwned.length);
  for (const [ref] of aliceOwned) assert.equal((await ref.get()).exists, false);
  for (const [ref] of preserved) assert.equal((await ref.get()).exists, true);
  // Replaying a completed command is a no-op.
  assert.equal((await step()).status, 'completed');
});
