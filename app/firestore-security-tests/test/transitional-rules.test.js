// A02 / Etapa 1B — transitional rules (firestore.rules.transitional).
// Runs inside the same isolated emulator as the proposed suite, under its own
// demo project, loading the transitional file directly. Nothing is deployed.
import test, { after, before, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { doc, deleteDoc, setDoc, updateDoc, writeBatch } from 'firebase/firestore';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import { firestoreHost, firestorePort } from './proposed-rules-environment.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const appRoot = path.resolve(here, '..', '..');
const proposedPath = path.join(appRoot, 'firestore.rules.proposed');
const transitionalPath = path.join(appRoot, 'firestore.rules.transitional');
const projectId = 'demo-orbit-transitional';

let env;

before(async () => {
  assert.equal(
    process.env.FIRESTORE_EMULATOR_HOST,
    `${firestoreHost}:${firestorePort}`,
    'tests must run only through the isolated Firestore Emulator',
  );
  env = await initializeTestEnvironment({
    projectId,
    firestore: {
      host: firestoreHost,
      port: firestorePort,
      rules: fs.readFileSync(transitionalPath, 'utf8'),
    },
  });
});

beforeEach(async () => {
  await env.clearFirestore();
});

after(async () => {
  if (env) {
    await env.clearFirestore();
    await env.cleanup();
  }
});

async function seed(documentPath, data) {
  await env.withSecurityRulesDisabled(async (context) => {
    await setDoc(doc(context.firestore(), documentPath), data);
  });
}

// Timestamps written by builds before 1B: local ISO without a time zone.
const L0 = '2026-11-20T10:00:00.000';
const L1 = '2026-11-20T11:00:00.000';
const L2 = '2026-11-20T12:00:00.000';
const Z1 = '2026-11-20T14:00:00.000Z';

// Exactly the keys the pre-1B app writes (no clientBuild, no reopen fields).
const oldTask = (id, overrides = {}) => ({
  id, scopeId: 'home', scope: 'shared', title: 'Dishes', notes: null,
  assigneeId: null, status: 'pending', dueAt: null, repeatEveryDays: null,
  createdAt: L0, updatedAt: L0, completedAt: null, completedByUserId: null,
  listId: null, taskCategory: null, reminderMinutesBefore: null,
  lastRemindedAt: null, lastRemindedByUserId: null, markedOverdueAt: null,
  routineId: null, routineStepIndex: null, previousTaskId: null, ...overrides,
});
const oldList = (id, overrides = {}) => ({
  id, scopeId: 'home', name: 'Groceries', type: 'shopping', status: 'active',
  createdAt: L0, updatedAt: L0, financialReferenceId: null, ...overrides,
});
const oldItem = (id, overrides = {}) => ({
  id, listId: 'list-1', scopeId: 'home', displayName: 'Milk', identityKey: 'milk',
  status: 'pending', createdAt: L0, createdBy: 'alice', updatedAt: L0,
  completedAt: null, completedBy: null, quantity: 1, unit: 'unit', productId: null,
  financialReferenceId: null, ...overrides,
});
const oldRoutine = (id, overrides = {}) => ({
  id, scopeId: 'home', name: 'Morning',
  steps: [{title: 'Coffee', notes: null, delayMinutes: 0, assigneeId: null}],
  repeatEveryDays: null, createdAt: L0, updatedAt: L0, ...overrides,
});

test('TR-00 transitional rules differ from the proposed rules only in the timestamp format', () => {
  const normalize = (source) => source
    .split(/\r?\n/)
    .filter((line) => !line.startsWith('// ') && !line.includes('// Transitional:'))
    .map((line) => line.replace('([.][0-9]{1,6})?Z?$', '([.][0-9]{1,6})?Z$'))
    .join('\n');
  assert.equal(
    normalize(fs.readFileSync(transitionalPath, 'utf8')),
    normalize(fs.readFileSync(proposedPath, 'utf8')),
  );
});

test('TR-01 a pre-1B app keeps creating, editing and completing with local timestamps', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  const alice = env.authenticatedContext('alice').firestore();
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/t1'), oldTask('t1')));
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/t1'), oldTask('t1', {title: 'Edited', updatedAt: L1})));
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/t1'), oldTask('t1', {
    title: 'Edited', status: 'completed', completedAt: L2, completedByUserId: 'alice', updatedAt: L2,
  })));
  await assertSucceeds(setDoc(doc(alice, 'household_lists/list-1'), oldList('list-1')));
  await assertSucceeds(setDoc(doc(alice, 'household_routines/r1'), oldRoutine('r1')));
  await assertSucceeds(setDoc(doc(alice, 'household_list_items/i1'), oldItem('i1')));
  // Manual purchase (base64-style event id, no clientBuild), then un-check.
  const purchase = writeBatch(alice);
  purchase.set(doc(alice, 'household_list_items/i1'), oldItem('i1', {
    status: 'purchased', completedAt: L1, completedBy: 'alice', updatedAt: L1,
  }));
  purchase.set(doc(alice, 'household_list_purchase_events/legacy-event'), {
    id: 'legacy-event', itemId: 'i1', listId: 'list-1', scopeId: 'home', displayName: 'Milk',
    identityKey: 'milk', purchasedAt: L1, purchasedBy: 'alice', source: null, sourceReferenceId: null,
  });
  await assertSucceeds(purchase.commit());
  await assertSucceeds(setDoc(doc(alice, 'household_list_items/i1'), oldItem('i1', {updatedAt: L2})));
  // UTC timestamps of the new app are accepted too.
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/t2'), oldTask('t2', {
    createdAt: Z1, updatedAt: Z1, clientBuild: 2,
  })));
});

test('TR-02 everything except the timestamp format stays strict', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_tasks/t1', oldTask('t1'));
  await seed('household_routines/shared', oldRoutine('shared'));
  await seed('household_lists/list-1', oldList('list-1'));
  await seed('household_list_items/i1', oldItem('i1'));
  const alice = env.authenticatedContext('alice').firestore();
  const {updatedAt, ...withoutUpdatedAt} = oldTask('t2');
  assert.ok(updatedAt);
  for (const write of [
    () => setDoc(doc(alice, 'household_tasks/t2'), withoutUpdatedAt),
    () => setDoc(doc(alice, 'household_tasks/t2'), oldTask('t2', {updatedAt: '20/11/2026'})),
    () => setDoc(doc(alice, 'household_tasks/t2'), oldTask('t2', {hidden: true})),
    () => setDoc(doc(alice, 'household_tasks/t2'), oldTask('t2', {scope: 'personal'})),
    () => updateDoc(doc(alice, 'household_tasks/t1'), {title: 'Same time'}),
    () => updateDoc(doc(alice, 'household_tasks/t1'), {
      status: 'completed', completedAt: L1, completedByUserId: 'bob', updatedAt: L1,
    }),
    () => updateDoc(doc(alice, 'household_tasks/t1'), {scopeId: 'user:alice', updatedAt: L1}),
    () => deleteDoc(doc(alice, 'household_routines/shared')),
    () => setDoc(doc(alice, 'household_list_items/i2'), oldItem('i2', {createdBy: 'bob'})),
  ]) await assertFails(write());
  // A purchase attributed to the partner still needs the real transaction.
  const forged = writeBatch(alice);
  forged.update(doc(alice, 'household_list_items/i1'), {
    status: 'purchased', completedAt: L1, completedBy: 'bob',
    financialReferenceId: 'tx-missing:line', updatedAt: L1,
  });
  forged.set(doc(alice, 'household_list_purchase_events/financial:tx-missing:i1'), {
    id: 'financial:tx-missing:i1', itemId: 'i1', listId: 'list-1', scopeId: 'home',
    displayName: 'Milk', identityKey: 'milk', purchasedAt: L1, purchasedBy: 'bob',
    source: 'financialTransaction', sourceReferenceId: 'tx-missing:line',
  });
  await assertFails(forged.commit());
});

test('TR-03 the minimum version gate blocks pre-1B builds once configured', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  const alice = env.authenticatedContext('alice').firestore();
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/before'), oldTask('before')));
  await seed('appConfig/minimumVersion', {minBuild: 2});
  await assertFails(setDoc(doc(alice, 'household_tasks/after'), oldTask('after')));
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/after'), oldTask('after', {clientBuild: 2})));
});
