import test, { after, before, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { createMockUserToken } from '@firebase/util';
import worker from '../../notification-worker/src/index.js';
import {
  limit,
  collection,
  collectionGroup,
  orderBy,
  doc,
  getDoc,
  getDocs,
  query,
  setDoc,
  updateDoc,
  deleteDoc,
  where,
  writeBatch,
} from 'firebase/firestore';
import { assertFails, assertSucceeds } from '@firebase/rules-unit-testing';
import { createCandidateTestEnvironment } from './proposed-rules-environment.js';

let env;

before(async () => {
  env = await createCandidateTestEnvironment();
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

async function seed(path, data) {
  await env.withSecurityRulesDisabled(async (context) => {
    await setDoc(doc(context.firestore(), path), data);
  });
}

test('GOAL-01: goals and append-only movements cannot be read or written directly', async () => {
  await seed('wallets/solo-goal-wallet', {type: 'individual', ownerId: 'alice', memberIds: ['alice']});
  await seed('savingsGoals/goal-1', {id: 'goal-1', walletId: 'solo-goal-wallet',
    createdByUserId: 'alice', memberIds: ['alice'], name: 'Reserva',
    targetAmount: 100, savedAmount: 10, status: 'active'});
  await seed('savingsGoals/goal-1/movements/move-1', {id: 'move-1', amount: 10,
    createdByUserId: 'alice'});
  const owner = env.authenticatedContext('alice').firestore();
  const outsider = env.authenticatedContext('outsider').firestore();
  for (const client of [owner, outsider]) {
    await assertFails(getDoc(doc(client, 'savingsGoals/goal-1')));
    await assertFails(getDocs(collection(client, 'savingsGoals/goal-1/movements')));
    await assertFails(setDoc(doc(client, 'savingsGoals/new-goal'), {name: 'Injected'}));
    await assertFails(updateDoc(doc(client, 'savingsGoals/goal-1'), {savedAmount: 999}));
    await assertFails(deleteDoc(doc(client, 'savingsGoals/goal-1/movements/move-1')));
  }
});

const consumptionEvent = (overrides = {}) => ({
  id: 'event-1', productId: 'product-1', scopeId: 'home', type: 'started',
  source: 'userFeedback', occurredAt: '2026-11-20T10:00:00.000Z',
  recordedAt: '2026-11-20T10:00:00.000Z', recordedByUserId: 'alice',
  remainingQuantity: null, remainingUnit: null, purchaseId: null,
  purchaseItemId: null, priceObservationId: null, exceptionalReason: null,
  exceptionalReasonNote: null, pauseUntil: null, supersedesEventId: null,
  isActive: true, invalidatedAt: null, invalidatedByUserId: null,
  invalidationReason: null, schemaVersion: 1, ...overrides,
});

const listItem = (id, overrides = {}) => ({
  id, listId: 'list-1', scopeId: 'home', displayName: 'Milk',
  identityKey: 'milk', status: 'pending',
  createdAt: '2026-11-20T10:00:00.000Z', createdBy: 'alice',
  updatedAt: '2026-11-20T10:00:00.000Z', completedAt: null,
  completedBy: null, quantity: 1, unit: 'unit', productId: null,
  financialReferenceId: null, ...overrides,
});

test('T-G05/T-G06 profile updates allow presentation fields but reject protected fields', async () => {
  await seed('users/alice', {displayName: 'Alice', role: 'user', createdAt: 't0'});
  const alice = env.authenticatedContext('alice').firestore();
  await assertSucceeds(updateDoc(doc(alice, 'users/alice'), {displayName: 'Alice A.', updatedAt: 't1'}));
  await assertFails(updateDoc(doc(alice, 'users/alice'), {role: 'admin'}));
  await assertFails(updateDoc(doc(alice, 'users/alice'), {createdAt: 't2'}));
});

test('A02 only the Solo owner can get principal; no client writes or wallet listing', async () => {
  const path = 'users/alice/wallets/principal';
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const anonymous = env.unauthenticatedContext().firestore();
  assert.equal((await assertSucceeds(getDoc(doc(alice, path)))).exists(), false);
  await assertFails(setDoc(doc(alice, path), {ownerId: 'alice', balance: 0}));
  await seed(path, {ownerId: '', type: 'individual', balance: 10});
  await assertSucceeds(getDoc(doc(alice, path)));
  await seed(path, {ownerId: 'alice', type: 'individual', balance: 10});
  await assertSucceeds(getDoc(doc(alice, path)));
  await assertFails(getDoc(doc(bob, path)));
  await assertFails(getDoc(doc(anonymous, path)));
  await assertFails(getDocs(collection(alice, 'users/alice/wallets')));
  await assertFails(updateDoc(doc(alice, path), {balance: 11}));
  await assertFails(deleteDoc(doc(alice, path)));
  await seed('users/alice/wallets/other', {ownerId: 'alice', type: 'individual'});
  await assertFails(getDoc(doc(alice, 'users/alice/wallets/other')));
  await seed(path, {ownerId: 'bob', type: 'individual'});
  await assertFails(getDoc(doc(alice, path)));
  await seed(path, {ownerId: 'alice', type: 'shared'});
  await assertFails(getDoc(doc(alice, path)));
});

test('T-G03/T-G04 active household members read while outsiders and removed members are denied', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  const alice = env.authenticatedContext('alice').firestore();
  const outsider = env.authenticatedContext('mallory').firestore();
  await assertSucceeds(getDoc(doc(alice, 'households/home')));
  await assertFails(getDoc(doc(outsider, 'households/home')));
  await seed('households/home', {status: 'active', memberIds: ['bob']});
  await assertFails(getDoc(doc(alice, 'households/home')));
});

// --- Household tasks, routines, lists and items (A02 / Etapa 1B) ---
const T0 = '2026-11-20T10:00:00.000Z';
const T1 = '2026-11-20T11:00:00.000Z';
const T2 = '2026-11-20T12:00:00.000Z';
const T3 = '2026-11-20T13:00:00.000Z';

const taskRow = (id, overrides = {}) => ({
  id, scopeId: 'home', scope: 'shared', title: 'Dishes', notes: null,
  assigneeId: null, status: 'pending', dueAt: null, repeatEveryDays: null,
  createdAt: T0, updatedAt: T0, completedAt: null, completedByUserId: null,
  listId: null, taskCategory: null, reminderMinutesBefore: null,
  lastRemindedAt: null, lastRemindedByUserId: null, markedOverdueAt: null,
  routineId: null, routineStepIndex: null, previousTaskId: null, ...overrides,
});
const routineRow = (id, overrides = {}) => ({
  id, scopeId: 'home', name: 'Morning',
  steps: [{title: 'Coffee', notes: null, delayMinutes: 0, assigneeId: null}],
  repeatEveryDays: null, createdAt: T0, updatedAt: T0, ...overrides,
});
const listRow = (id, overrides = {}) => ({
  id, scopeId: 'home', name: 'Groceries', type: 'shopping', status: 'active',
  createdAt: T0, updatedAt: T0, financialReferenceId: null, ...overrides,
});
const eventRow = (id, overrides = {}) => ({
  id, itemId: 'item-1', listId: 'list-1', scopeId: 'home', displayName: 'Milk',
  identityKey: 'milk', purchasedAt: T1, purchasedBy: 'alice', source: null,
  sourceReferenceId: null, revertsEventId: null, ...overrides,
});
const householdRows = [
  ['household_lists', listRow, 'name'],
  ['household_tasks', taskRow, 'title'],
  ['household_routines', routineRow, 'name'],
];

async function unseed(path) {
  await env.withSecurityRulesDisabled(async (context) => {
    await deleteDoc(doc(context.firestore(), path));
  });
}

test('T-G10 personal routine scope is isolated to its owner', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  await assertSucceeds(setDoc(doc(alice, 'household_routines/r1'),
    routineRow('r1', {scopeId: 'user:alice', name: 'Private routine'})));
  await assertSucceeds(getDoc(doc(alice, 'household_routines/r1')));
  await assertFails(getDoc(doc(bob, 'household_routines/r1')));
});

test('T-G05 routine scope is immutable across personal and household scopes', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('household_routines/r1', routineRow('r1', {scopeId: 'user:alice'}));
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(updateDoc(doc(alice, 'household_routines/r1'), {scopeId: 'home', updatedAt: T1}));
});

test('A02 identity and creation time stay immutable for lists, tasks, and routines', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const outsider = env.authenticatedContext('mallory').firestore();
  for (const [collection, row, field] of householdRows) {
    const path = `${collection}/entry`;
    await seed(path, row('entry'));
    await assertSucceeds(updateDoc(doc(alice, path), {[field]: 'Edited', updatedAt: T1}));
    await assertSucceeds(updateDoc(doc(bob, path), {[field]: 'Shared edit', updatedAt: T2}));
    for (const change of [
      {id: 'other'}, {createdAt: T3}, {scopeId: 'user:alice'}, {[field]: 'Mixed', createdAt: T3},
    ]) await assertFails(updateDoc(doc(alice, path), {...change, updatedAt: T3}));
    await assertFails(updateDoc(doc(outsider, path), {[field]: 'Stolen', updatedAt: T3}));
    await seed('households/home', {status: 'active', memberIds: ['bob']});
    await assertFails(updateDoc(doc(alice, path), {[field]: 'Removed member', updatedAt: T3}));
    await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
    await assertFails(setDoc(doc(alice, `${collection}/new`), row('different')));
  }
});

test('A02 item creation cannot forge author or document identity', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('household_lists/list-1', listRow('list-1'));
  const alice = env.authenticatedContext('alice').firestore();
  await assertSucceeds(setDoc(doc(alice, 'household_list_items/own'),
    listItem('own', {createdBy: 'alice'})));
  await assertFails(setDoc(doc(alice, 'household_list_items/forged'),
    listItem('forged', {createdBy: 'mallory'})));
  await assertFails(setDoc(doc(alice, 'household_list_items/wrong'),
    listItem('elsewhere', {createdBy: 'alice'})));
});

test('1B updatedAt is a required UTC ISO string that changes on every update', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('household_lists/list-1', listRow('list-1'));
  const alice = env.authenticatedContext('alice').firestore();
  const rows = [
    ...householdRows.map(([collection, row]) => [collection, row]),
    ['household_list_items', listItem],
  ];
  for (const [collection, row] of rows) {
    const id = `${collection}-ok`;
    const {updatedAt, ...withoutUpdatedAt} = row(id);
    const {createdAt, ...withoutCreatedAt} = row(id);
    assert.ok(updatedAt && createdAt);
    for (const invalid of [
      withoutUpdatedAt, withoutCreatedAt,
      row(id, {updatedAt: '2026-11-20T10:00:00.000'}),
      row(id, {createdAt: '2026-11-20T10:00:00.000'}),
      row(id, {updatedAt: ''}),
      row(id, {updatedAt: 1763632800000}),
      row(id, {updatedAt: '20/11/2026 10:00'}),
    ]) await assertFails(setDoc(doc(alice, `${collection}/${id}`), invalid));
    const path = `${collection}/${id}`;
    await assertSucceeds(setDoc(doc(alice, path), row(id)));
    await assertFails(updateDoc(doc(alice, path), {updatedAt: T0}));
    await assertFails(updateDoc(doc(alice, path), {updatedAt: '2026-11-20T11:00:00.000'}));
    await assertFails(updateDoc(doc(alice, path), {updatedAt: 42}));
    await assertSucceeds(updateDoc(doc(alice, path), {updatedAt: '2026-11-20T11:00:00.123456Z'}));
    await assertSucceeds(updateDoc(doc(alice, path), {updatedAt: T2}));
  }
});

test('A02 task assignments and list/routine links require the current shared scope', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('households/other', {status: 'active', memberIds: ['mallory']});
  await seed('household_lists/own', listRow('own'));
  await seed('household_lists/foreign', listRow('foreign', {scopeId: 'other'}));
  await seed('household_routines/own', routineRow('own'));
  await seed('household_routines/foreign', routineRow('foreign', {scopeId: 'other'}));
  const alice = env.authenticatedContext('alice').firestore();
  const outsider = env.authenticatedContext('mallory').firestore();
  const path = 'household_tasks/linked';
  const row = taskRow('linked', {assigneeId: 'bob', listId: 'own', routineId: 'own', routineStepIndex: 0});
  await assertSucceeds(setDoc(doc(alice, path), row));
  for (const change of [
    {assigneeId: 'mallory'}, {listId: 'foreign'}, {listId: 'missing'},
    {routineId: 'foreign'}, {routineId: 'missing'}, {updatedAt: 42},
    {scopeId: 'other'}, {id: 'changed'}, {createdAt: 'changed'},
  ]) await assertFails(updateDoc(doc(alice, path), {updatedAt: T1, ...change}));
  await assertFails(setDoc(doc(outsider, 'household_tasks/outsider'), {...row, id: 'outsider'}));
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await assertFails(setDoc(doc(alice, 'household_tasks/new-bob'), taskRow('new-bob', {assigneeId: 'bob'})));
  await assertFails(updateDoc(doc(alice, path), {assigneeId: 'mallory', updatedAt: T1}));
  await seed('households/home', {status: 'active', memberIds: ['bob']});
  await assertFails(updateDoc(doc(alice, path), {updatedAt: T1}));
});

test('1B task links are revalidated only when they change', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_lists/own', listRow('own'));
  await seed('household_routines/own', routineRow('own'));
  await seed('household_tasks/linked', taskRow('linked', {
    listId: 'own', routineId: 'own', routineStepIndex: 0, assigneeId: 'bob',
  }));
  await unseed('household_lists/own');
  await unseed('household_routines/own');
  const alice = env.authenticatedContext('alice').firestore();
  await assertSucceeds(updateDoc(doc(alice, 'household_tasks/linked'), {
    status: 'completed', completedAt: T1, completedByUserId: 'alice', updatedAt: T1,
  }));
  await assertSucceeds(updateDoc(doc(alice, 'household_tasks/linked'), {
    markedOverdueAt: T2, updatedAt: T2,
  }));
  await assertFails(updateDoc(doc(alice, 'household_tasks/linked'), {listId: 'missing', updatedAt: T3}));
  await assertFails(updateDoc(doc(alice, 'household_tasks/linked'), {routineId: 'missing', updatedAt: T3}));
  await assertSucceeds(updateDoc(doc(alice, 'household_tasks/linked'), {listId: null, updatedAt: T3}));
});

test('1B task, routine, list and item writes accept only known fields and values', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('household_lists/list-1', listRow('list-1'));
  const alice = env.authenticatedContext('alice').firestore();
  for (const [path, invalid] of [
    ['household_tasks/extra', taskRow('extra', {hidden: true})],
    ['household_tasks/status', taskRow('status', {status: 'done'})],
    ['household_tasks/scope', taskRow('scope', {scope: 'personal'})],
    ['household_tasks/solo', taskRow('solo', {scopeId: 'user:alice', scope: 'shared'})],
    ['household_tasks/no-scope', (({scope, ...row}) => row)(taskRow('no-scope'))],
    ['household_routines/extra', routineRow('extra', {createdBy: 'alice'})],
    ['household_routines/empty', routineRow('empty', {steps: []})],
    ['household_routines/not-list', routineRow('not-list', {steps: 'Coffee'})],
    ['household_lists/extra', listRow('extra', {ownerId: 'alice'})],
    ['household_lists/type', listRow('type', {type: 'wishlist'})],
    ['household_lists/status', listRow('status', {status: 'deleted'})],
    ['household_lists/financial', listRow('financial', {financialReferenceId: 'tx-1'})],
    ['household_list_items/extra', listItem('extra', {price: 10})],
    ['household_list_items/status', listItem('status', {status: 'gone'})],
  ]) await assertFails(setDoc(doc(alice, path), invalid));
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/solo-ok'),
    taskRow('solo-ok', {scopeId: 'user:alice', scope: 'personal'})));
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/shared-ok'), taskRow('shared-ok')));
  await assertFails(updateDoc(doc(alice, 'household_tasks/shared-ok'), {hidden: true, updatedAt: T1}));
  await assertFails(updateDoc(doc(alice, 'household_tasks/shared-ok'), {status: 'archived', updatedAt: T1}));
  await assertFails(updateDoc(doc(alice, 'household_tasks/shared-ok'), {scope: 'personal', updatedAt: T1}));
  await assertSucceeds(updateDoc(doc(alice, 'household_tasks/shared-ok'), {status: 'cancelled', updatedAt: T1}));
  await assertFails(updateDoc(doc(alice, 'household_lists/list-1'), {status: 'deleted', updatedAt: T1}));
  await assertFails(updateDoc(doc(alice, 'household_lists/list-1'), {financialReferenceId: 'tx-1', updatedAt: T1}));
  await assertSucceeds(updateDoc(doc(alice, 'household_lists/list-1'), {status: 'archived', updatedAt: T1}));
});

test('1B a legacy task without scope can be rewritten once scope is coherent', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  const {scope, ...legacy} = taskRow('legacy', {updatedAt: '2026-11-20T10:00:00.000'});
  assert.equal(scope, 'shared');
  await seed('household_tasks/legacy', legacy);
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(setDoc(doc(alice, 'household_tasks/legacy'), {...legacy, scope: 'personal', updatedAt: T1}));
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/legacy'), {...legacy, scope: 'shared', updatedAt: T1}));
});

test('1B authorship fields name the caller or keep the stored value', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_tasks/task', taskRow('task'));
  await seed('household_tasks/done-by-bob', taskRow('done-by-bob', {
    status: 'completed', completedAt: T0, completedByUserId: 'bob', lastRemindedByUserId: 'bob',
  }));
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(updateDoc(doc(alice, 'household_tasks/task'), {
    status: 'completed', completedAt: T1, completedByUserId: 'bob', updatedAt: T1,
  }));
  await assertFails(updateDoc(doc(alice, 'household_tasks/task'), {
    lastRemindedAt: T1, lastRemindedByUserId: 'bob', updatedAt: T1,
  }));
  await assertFails(setDoc(doc(alice, 'household_tasks/forged'), taskRow('forged', {
    status: 'completed', completedByUserId: 'bob',
  })));
  await assertSucceeds(updateDoc(doc(alice, 'household_tasks/task'), {
    status: 'completed', completedAt: T1, completedByUserId: 'alice', updatedAt: T1,
  }));
  await assertSucceeds(updateDoc(doc(alice, 'household_tasks/done-by-bob'), {
    notes: 'Kept author', updatedAt: T1,
  }));
  await assertFails(updateDoc(doc(alice, 'household_tasks/done-by-bob'), {
    completedByUserId: 'mallory', updatedAt: T2,
  }));
});

test('A02 list item and append-only event links reject absent or cross-scope parents', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('household_lists/home-list', listRow('home-list'));
  await seed('household_lists/foreign-list', listRow('foreign-list', {scopeId: 'user:bob'}));
  const alice = env.authenticatedContext('alice').firestore();
  const validItem = listItem('linked-item', {listId: 'home-list'});
  await assertSucceeds(setDoc(doc(alice, 'household_list_items/linked-item'), validItem));
  await assertFails(setDoc(doc(alice, 'household_list_items/wrong-list'),
    listItem('wrong-list', {listId: 'foreign-list'})));
  await assertFails(setDoc(doc(alice, 'household_list_items/no-list'),
    listItem('no-list', {listId: 'missing'})));
  const event = eventRow('linked-event', {itemId: 'linked-item', listId: 'home-list'});
  // A purchase event alone, with the item still pending, is rejected.
  await assertFails(setDoc(doc(alice, 'household_list_purchase_events/linked-event'), event));
  const purchase = writeBatch(alice);
  purchase.update(doc(alice, 'household_list_items/linked-item'), {
    status: 'purchased', completedAt: T1, completedBy: 'alice', updatedAt: T1,
  });
  purchase.set(doc(alice, 'household_list_purchase_events/linked-event'), event);
  await assertSucceeds(purchase.commit());
  await assertFails(setDoc(doc(alice, 'household_list_purchase_events/bad-list'),
    {...event, id: 'bad-list', listId: 'foreign-list'}));
  await assertFails(setDoc(doc(alice, 'household_list_purchase_events/bad-item'),
    {...event, id: 'bad-item', itemId: 'missing'}));
  await assertFails(setDoc(doc(alice, 'household_list_purchase_events/forged-buyer'),
    {...event, id: 'forged-buyer', purchasedBy: 'bob'}));
  await assertFails(setDoc(doc(alice, 'household_list_purchase_events/extra'),
    {...event, id: 'extra', price: 10}));
  await assertFails(updateDoc(doc(alice, 'household_list_purchase_events/linked-event'), {purchasedAt: T2}));
  await assertFails(deleteDoc(doc(alice, 'household_list_purchase_events/linked-event')));
});

test('1B un-checking a purchase appends one reverted event for that purchase', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_lists/list-1', listRow('list-1'));
  await seed('household_list_items/item-1', listItem('item-1', {
    status: 'purchased', completedAt: T1, completedBy: 'alice', updatedAt: T1,
  }));
  await seed('household_list_purchase_events/purchase', eventRow('purchase'));
  await seed('household_list_purchase_events/other-purchase', eventRow('other-purchase', {itemId: 'item-2'}));
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const pending = (updatedAt) => ({status: 'pending', completedAt: null, completedBy: null, updatedAt});
  const reverted = (overrides = {}) => eventRow('reverted_purchase', {
    purchasedAt: T2, source: 'reverted', revertsEventId: 'purchase', ...overrides,
  });
  const undo = (db, id, event, updatedAt = T2) => {
    const batch = writeBatch(db);
    batch.update(doc(db, 'household_list_items/item-1'), pending(updatedAt));
    batch.set(doc(db, `household_list_purchase_events/${id}`), event);
    return batch.commit();
  };
  // The item must go back to pending in the same write.
  await assertFails(setDoc(doc(alice, 'household_list_purchase_events/reverted_purchase'), reverted()));
  for (const [id, event] of [
    ['random-id', reverted({id: 'random-id'})],
    ['reverted_missing', reverted({id: 'reverted_missing', revertsEventId: 'missing'})],
    ['reverted_purchase', reverted({revertsEventId: null})],
    ['reverted_purchase', reverted({purchasedBy: 'bob'})],
    ['reverted_other-purchase', reverted({id: 'reverted_other-purchase', revertsEventId: 'other-purchase'})],
  ]) await assertFails(undo(alice, id, event));
  await assertSucceeds(undo(alice, 'reverted_purchase', reverted()));
  // A second device reverting the same purchase cannot add a second event.
  await assertFails(undo(bob, 'reverted_purchase', reverted({purchasedBy: 'bob'}), T3));
  // A reverted event cannot itself be reverted.
  await assertFails(setDoc(doc(alice, 'household_list_purchase_events/reverted_reverted_purchase'),
    reverted({id: 'reverted_reverted_purchase', revertsEventId: 'reverted_purchase'})));
});

test('1B a purchase names the paying partner only when a real shared transaction proves it', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob'], walletId: 'w-home'});
  await seed('wallets/w-home', {type: 'shared', ownerId: 'alice', memberIds: ['alice', 'bob']});
  await seed('wallets/w-home/transactions/tx-bob', {paidByMemberId: 'bob', walletId: 'w-home'});
  await seed('wallets/w-home/transactions/tx-alice', {paidByMemberId: 'alice', walletId: 'w-home'});
  await seed('wallets/w-other', {type: 'shared', ownerId: 'mallory', memberIds: ['mallory', 'bob']});
  await seed('wallets/w-other/transactions/tx-other', {paidByMemberId: 'bob', walletId: 'w-other'});
  await seed('household_lists/list-1', listRow('list-1'));
  const alice = env.authenticatedContext('alice').firestore();
  const purchase = (itemId, transactionId, payer, {eventId, itemChange = {}, eventChange = {}} = {}) => {
    const reference = `${transactionId}:receipt-line`;
    const id = eventId ?? `financial:${transactionId}:${itemId}`;
    const batch = writeBatch(alice);
    batch.update(doc(alice, `household_list_items/${itemId}`), {
      status: 'purchased', completedAt: T1, completedBy: payer,
      financialReferenceId: reference, updatedAt: T1, ...itemChange,
    });
    batch.set(doc(alice, `household_list_purchase_events/${id}`), eventRow(id, {
      itemId, purchasedBy: payer, source: 'financialTransaction',
      sourceReferenceId: reference, ...eventChange,
    }));
    return batch.commit();
  };
  const items = ['paid-by-bob', 'self', 'no-transaction', 'wrong-payer', 'other-wallet',
    'outsider', 'wrong-id', 'ref-mismatch', 'item-forged', 'manual-forged'];
  for (const id of items) await seed(`household_list_items/${id}`, listItem(id));
  // The real transaction paid by Bob lets Alice record Bob as the buyer.
  await assertSucceeds(purchase('paid-by-bob', 'tx-bob', 'bob'));
  // Recording oneself as the buyer needs no transaction lookup.
  await assertSucceeds(purchase('self', 'tx-anything', 'alice'));
  await assertFails(purchase('no-transaction', 'tx-missing', 'bob'));
  await assertFails(purchase('wrong-payer', 'tx-alice', 'bob'));
  await assertFails(purchase('other-wallet', 'tx-other', 'bob'));
  await assertFails(purchase('outsider', 'tx-bob', 'mallory'));
  await assertFails(purchase('wrong-id', 'tx-bob', 'bob', {eventId: 'financial_legacy-base64'}));
  await assertFails(purchase('ref-mismatch', 'tx-bob', 'bob', {itemChange: {financialReferenceId: 'tx-bob:other'}}));
  // The item cannot name Bob unless the validated event names Bob too.
  await assertFails(purchase('item-forged', 'tx-alice', 'alice', {itemChange: {completedBy: 'bob'}}));
  // A manual purchase (no transaction) can only name the caller.
  const manual = writeBatch(alice);
  manual.update(doc(alice, 'household_list_items/manual-forged'), {
    status: 'purchased', completedAt: T1, completedBy: 'bob', updatedAt: T1,
  });
  manual.set(doc(alice, 'household_list_purchase_events/manual-forged'),
    eventRow('manual-forged', {itemId: 'manual-forged', purchasedBy: 'bob'}));
  await assertFails(manual.commit());
});

test('1B items cannot be added to an archived list but stay editable after list removal', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('household_lists/archived', listRow('archived', {status: 'archived'}));
  await seed('household_lists/active', listRow('active'));
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(setDoc(doc(alice, 'household_list_items/archived-item'),
    listItem('archived-item', {listId: 'archived'})));
  await assertSucceeds(setDoc(doc(alice, 'household_list_items/active-item'),
    listItem('active-item', {listId: 'active'})));
  await unseed('household_lists/active');
  await assertSucceeds(updateDoc(doc(alice, 'household_list_items/active-item'), {
    displayName: 'Orphan', identityKey: 'orphan', updatedAt: T1,
  }));
  await assertSucceeds(deleteDoc(doc(alice, 'household_list_items/active-item')));
});

test('LIST update permits mutable fields while preserving identity and scope', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_list_items/item-1', listItem('item-1'));
  const alice = env.authenticatedContext('alice').firestore();
  await assertSucceeds(updateDoc(doc(alice, 'household_list_items/item-1'), {
    displayName: 'Whole milk', identityKey: 'whole milk', quantity: 2,
    updatedAt: '2026-11-20T11:00:00.000Z',
  }));
});

test('LIST update rejects scope, list, author, creation time, and mixed protected changes', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('households/other-home', {status: 'active', memberIds: ['alice']});
  const alice = env.authenticatedContext('alice').firestore();
  for (const [id, change] of Object.entries({
    scope: {scopeId: 'other-home'}, list: {listId: 'list-2'},
    author: {createdBy: 'mallory'}, created: {createdAt: '2026-11-21T10:00:00.000Z'},
    mixed: {displayName: 'Allowed field', createdBy: 'mallory'},
  })) {
    await seed(`household_list_items/${id}`, listItem(id));
    await assertFails(updateDoc(doc(alice, `household_list_items/${id}`), {...change, updatedAt: T1}));
  }
});

test('LIST update rejects a change to the item id', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('household_list_items/item-1', listItem('item-1'));
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(updateDoc(doc(alice, 'household_list_items/item-1'), {
    id: 'item-2', updatedAt: T1,
  }));
});

test('LIST update rejects outsider and member removed from the household', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_list_items/item-1', listItem('item-1'));
  const outsider = env.authenticatedContext('mallory').firestore();
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(updateDoc(doc(outsider, 'household_list_items/item-1'), {displayName: 'Stolen', updatedAt: T1}));
  await seed('households/home', {status: 'active', memberIds: ['bob']});
  await assertFails(updateDoc(doc(alice, 'household_list_items/item-1'), {displayName: 'After removal', updatedAt: T1}));
});

test('LIST delete permits a current member and rejects outsiders and other scopes', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('households/other-home', {status: 'active', memberIds: ['bob']});
  await seed('household_list_items/allowed', listItem('allowed'));
  await seed('household_list_items/denied', listItem('denied'));
  await seed('household_list_items/other', listItem('other', {scopeId: 'other-home'}));
  const alice = env.authenticatedContext('alice').firestore();
  const outsider = env.authenticatedContext('mallory').firestore();
  await assertSucceeds(deleteDoc(doc(alice, 'household_list_items/allowed')));
  await assertFails(deleteDoc(doc(outsider, 'household_list_items/denied')));
  await assertFails(deleteDoc(doc(alice, 'household_list_items/other')));
});

test('T-G05 list items cannot be moved from an unauthorized scope into an authorized scope', async () => {
  await seed('households/alice-home', {status: 'active', memberIds: ['alice']});
  await seed('household_list_items/item-1', listItem('item-1', {scopeId: 'user:bob', listId: 'list-bob'}));
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(updateDoc(doc(alice, 'household_list_items/item-1'), {
    scopeId: 'alice-home', listId: 'list-alice', title: 'Captured item', updatedAt: T1,
  }));
});

test('A02 Solo list conversion is denied atomically while existing shared lists remain usable', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_lists/solo', listRow('solo', {scopeId: 'user:alice', name: 'Private'}));
  await seed('household_lists/shared', listRow('shared', {name: 'Shared'}));
  await seed('household_list_items/solo-item', listItem('solo-item', {
    scopeId: 'user:alice', listId: 'solo',
  }));
  await seed('household_list_purchase_events/history', eventRow('history', {
    itemId: 'solo-item', listId: 'solo', scopeId: 'user:alice',
  }));
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const outsider = env.authenticatedContext('mallory').firestore();
  const batch = writeBatch(alice);
  batch.update(doc(alice, 'household_lists/solo'), {scopeId: 'home', updatedAt: T1});
  batch.update(doc(alice, 'household_list_items/solo-item'), {scopeId: 'home', updatedAt: T1});
  batch.update(doc(alice, 'household_list_purchase_events/history'), {scopeId: 'home'});
  await assertFails(batch.commit());
  assert.equal((await getDoc(doc(alice, 'household_lists/solo'))).data().scopeId, 'user:alice');
  assert.equal((await getDoc(doc(alice, 'household_list_items/solo-item'))).data().scopeId, 'user:alice');
  assert.equal((await getDoc(doc(alice, 'household_list_purchase_events/history'))).data().scopeId, 'user:alice');
  await assertSucceeds(updateDoc(doc(alice, 'household_lists/solo'), {name: 'Edited private', updatedAt: T1}));
  await assertSucceeds(updateDoc(doc(bob, 'household_lists/shared'), {name: 'Edited shared', updatedAt: T1}));
  await assertFails(getDoc(doc(outsider, 'household_lists/shared')));
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await assertFails(updateDoc(doc(bob, 'household_lists/shared'), {name: 'Removed member', updatedAt: T2}));
});

test('1B only the Solo owner deletes a routine; shared routines are never deleted', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_routines/solo', routineRow('solo', {scopeId: 'user:alice'}));
  await seed('household_routines/shared', routineRow('shared'));
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  await assertFails(deleteDoc(doc(bob, 'household_routines/solo')));
  await assertFails(deleteDoc(doc(alice, 'household_routines/shared')));
  await assertFails(deleteDoc(doc(bob, 'household_routines/shared')));
  await assertSucceeds(deleteDoc(doc(alice, 'household_routines/solo')));
});

for (const [testId, collectionPath, key, value, fixture] of [
  ['T-Q11', 'household_list_items', 'listId', 'list-1', listItem('sample')],
  ['T-Q12b', 'consumption_events', 'productId', 'product-1', consumptionEvent()],
]) {
  test(`${testId} requires an authorized scope for Solo and household queries`, async () => {
    await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
    for (const [id, scopeId] of [['solo', 'user:alice'], ['shared', 'home'], ['foreign', 'user:bob']]) {
      await seed(`${collectionPath}/${id}`, {...fixture, id, scopeId});
    }
    const alice = env.authenticatedContext('alice').firestore();
    const outsider = env.authenticatedContext('mallory').firestore();
    const byScope = (db, scope) => getDocs(query(
      collection(db, collectionPath), where(key, '==', value), where('scopeId', '==', scope),
    ));
    for (const [scope, id] of [['user:alice', 'solo'], ['home', 'shared']]) {
      const result = await assertSucceeds(byScope(alice, scope));
      if (result.size !== 1 || result.docs[0].id !== id) {
        throw new Error(`${testId} returned unexpected documents for ${scope}`);
      }
    }
    await assertFails(byScope(alice, 'user:bob'));
    await assertFails(getDocs(query(collection(alice, collectionPath), where(key, '==', value))));
    await assertFails(byScope(outsider, 'home'));
    await seed('households/home', {status: 'active', memberIds: ['bob']});
    await assertFails(byScope(alice, 'home'));
  });
}

test('T-Q17 wallet queries preserve Solo and select only current shared memberships', async () => {
  await seed('wallets/solo', {type: 'individual', ownerId: 'alice', memberIds: ['alice']});
  await seed('wallets/home', {type: 'shared', ownerId: 'alice', memberIds: ['alice', 'bob']});
  await seed('wallets/other', {type: 'shared', ownerId: 'alice', memberIds: ['alice', 'eve']});
  const db = (uid) => env.authenticatedContext(uid).firestore();
  const shared = (uid) => getDocs(query(collection(db(uid), 'wallets'),
    where('type', '==', 'shared'), where('memberIds', 'array-contains', uid)));
  const ids = async (request) => (await assertSucceeds(request)).docs.map((entry) => entry.id).sort();
  const expectIds = async (request, expected) => {
    const actual = await ids(request);
    if (actual.join(',') !== expected) throw new Error(`Expected ${expected}; got ${actual}`);
  };
  await expectIds(getDocs(query(collection(db('alice'), 'wallets'),
    where('type', '==', 'individual'), where('ownerId', '==', 'alice'))), 'solo');
  await expectIds(shared('alice'), 'home,other');
  await expectIds(shared('bob'), 'home');
  await expectIds(shared('mallory'), '');
  await seed('wallets/home', {type: 'shared', ownerId: 'alice', memberIds: ['alice']});
  await expectIds(shared('bob'), '');
});

test('T-Q17 Worker uses real Firestore REST results before sending a reminder', async () => {
  const project = 'demo-orbit-security';
  const scope = 'household:alice|bob';
  await seed(`households/${scope}`, {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_tasks/task', {status: 'pending', scope: 'shared', scopeId: scope, assigneeId: 'bob'});
  await seed('wallets/solo', {type: 'individual', ownerId: 'alice', memberIds: ['alice', 'bob']});
  await seed('wallets/other', {type: 'shared', ownerId: 'alice', memberIds: ['alice', 'eve']});
  const db = new DatabaseSync(':memory:');
  db.exec(readFileSync(new URL('../../notification-worker/schema.sql', import.meta.url), 'utf8'));
  const fetch = globalThis.fetch;
  let actor = 'alice';
  const pushes = [];
  const results = [];
  globalThis.fetch = async (url, options) => {
    const target = new URL(url);
    if (target.hostname === 'identitytoolkit.googleapis.com') {
      return Response.json({users: [{localId: actor}]});
    }
    if (target.hostname === 'firestore.googleapis.com' && target.pathname.startsWith(`/v1/projects/${project}/`)) {
      const response = await fetch(`http://127.0.0.1:8088${target.pathname}`, options);
      if (target.pathname.endsWith(':runQuery') && response.ok) {
        results.push((await response.clone().json()).flatMap(row => row.document ? [row.document.name.split('/').pop()] : []).sort());
      }
      return response;
    }
    if (target.hostname === 'api.onesignal.com') {
      pushes.push(JSON.parse(options.body).include_aliases.external_id);
      return Response.json({id: 'synthetic-push'});
    }
    throw new Error('Unexpected outbound request');
  };
  const workerEnv = {
    FIREBASE_PROJECT_ID: project, FIREBASE_WEB_API_KEY: 'test',
    ONESIGNAL_APP_ID: 'test', ONESIGNAL_REST_API_KEY: 'test',
    DB: {prepare(sql) {return {bind(...args) {return {
      async first() {return db.prepare(sql).get(...args) ?? null;},
      async run() {return db.prepare(sql).run(...args);},
    };}};}},
  };
  const remind = () => worker.fetch(new Request('https://worker.test/household/reminders', {
    method: 'POST',
    headers: {Authorization: `Bearer ${createMockUserToken({sub: actor, iat: Math.floor(Date.now() / 1000)}, project)}`},
    body: JSON.stringify({reminderId: '12345678-1234-4234-8234-123456789abc', taskId: 'task'}),
  }), workerEnv);
  try {
    assert.equal((await remind()).status, 403);
    assert.deepEqual(results.at(-1), ['other']);
    assert.deepEqual(pushes, []);
    await seed('wallets/home', {type: 'shared', ownerId: 'bob', memberIds: ['alice', 'bob']});
    const accepted = await remind();
    assert.equal(accepted.status, 200, await accepted.text());
    assert.deepEqual(results.at(-1), ['home', 'other']);
    assert.deepEqual(pushes, [['bob']]);
    await seed('wallets/home', {type: 'shared', ownerId: 'bob', memberIds: ['bob']});
    assert.equal((await remind()).status, 403);
    assert.deepEqual(results.at(-1), ['other']);
    actor = 'mallory';
    assert.equal((await remind()).status, 403);
    assert.deepEqual(pushes, [['bob']]);
  } finally {
    globalThis.fetch = fetch;
    db.close();
  }
});

test('T-G07 purchase events are append-only', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('household_lists/list-1', listRow('list-1'));
  await seed('household_list_items/item-1', listItem('item-1', {
    status: 'purchased', completedAt: T1, completedBy: 'alice', updatedAt: T1,
  }));
  const alice = env.authenticatedContext('alice').firestore();
  await assertSucceeds(setDoc(doc(alice, 'household_list_purchase_events/event-1'), eventRow('event-1')));
  await assertFails(updateDoc(doc(alice, 'household_list_purchase_events/event-1'), {purchasedBy: 'bob'}));
  await assertFails(deleteDoc(doc(alice, 'household_list_purchase_events/event-1')));
});

test('CON creation and limited invalidation are authorized for a current member', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  const alice = env.authenticatedContext('alice').firestore();
  await assertSucceeds(setDoc(doc(alice, 'consumption_events/event-1'), consumptionEvent()));
  await assertSucceeds(updateDoc(doc(alice, 'consumption_events/event-1'), {
    isActive: false, invalidatedAt: '2026-11-20T12:00:00.000Z',
    invalidatedByUserId: 'alice', invalidationReason: 'Incorrect observation',
  }));
});

test('CON missing-document get stays denied while scoped create and later get succeed', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  const alice = env.authenticatedContext('alice').firestore();
  const outsider = env.authenticatedContext('mallory').firestore();
  const reference = doc(alice, 'consumption_events/new-event');
  await assertFails(getDoc(reference));
  await assertSucceeds(setDoc(reference, consumptionEvent({id: 'new-event'})));
  await assertSucceeds(getDoc(reference));
  await assertFails(getDoc(doc(outsider, 'consumption_events/new-event')));
});

test('CON invalidation rejects fields outside the allowlist and mixed changes', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  const alice = env.authenticatedContext('alice').firestore();
  for (const [id, change] of Object.entries({
    product: {productId: 'product-2'},
    mixed: {isActive: false, invalidatedAt: '2026-11-20T12:00:00.000Z', productId: 'product-2'},
    author: {isActive: false, invalidatedAt: '2026-11-20T12:00:00.000Z', recordedByUserId: 'mallory'},
    scope: {isActive: false, invalidatedAt: '2026-11-20T12:00:00.000Z', scopeId: 'user:alice'},
  })) {
    await seed(`consumption_events/${id}`, consumptionEvent({id}));
    await assertFails(updateDoc(doc(alice, `consumption_events/${id}`), change));
  }
});

test('CON invalidation rejects another user, spoofed invalidator, repeated update, and delete', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('consumption_events/event-1', consumptionEvent());
  const alice = env.authenticatedContext('alice').firestore();
  const outsider = env.authenticatedContext('mallory').firestore();
  const invalidation = {isActive: false, invalidatedAt: '2026-11-20T12:00:00.000Z'};
  await assertFails(updateDoc(doc(outsider, 'consumption_events/event-1'), invalidation));
  await assertFails(updateDoc(doc(alice, 'consumption_events/event-1'), {
    ...invalidation, invalidatedByUserId: 'mallory',
  }));
  await assertSucceeds(updateDoc(doc(alice, 'consumption_events/event-1'), {
    ...invalidation, invalidatedByUserId: 'alice', invalidationReason: null,
  }));
  await assertFails(updateDoc(doc(alice, 'consumption_events/event-1'), {invalidationReason: 'Changed later'}));
  await assertFails(deleteDoc(doc(alice, 'consumption_events/event-1')));
});

test('T-Q13 catalog reads expose published products only', async () => {
  await seed('catalogProducts/published', {name: 'Published', reviewStatus: 'published'});
  await seed('catalogProducts/draft', {name: 'Draft', reviewStatus: 'draft'});
  const alice = env.authenticatedContext('alice').firestore();
  await assertSucceeds(getDoc(doc(alice, 'catalogProducts/published')));
  await assertFails(getDoc(doc(alice, 'catalogProducts/draft')));
  const result = await assertSucceeds(getDocs(query(
    collection(alice, 'catalogProducts'),
    where('reviewStatus', '==', 'published'),
  )));
  if (result.docs.some((snapshot) => snapshot.id === 'draft')) {
    throw new Error('draft catalog entry leaked through published query');
  }
});

test('T-Q13 catalog variants inherit the published parent requirement', async () => {
  await seed('catalogProducts/published', {reviewStatus: 'published'});
  await seed('catalogProducts/published/variants/v1', {name: 'Allowed', reviewStatus: 'published'});
  await seed('catalogProducts/published/variants/draft', {name: 'Hidden', reviewStatus: 'draft'});
  await seed('catalogProducts/published/variants/missing', {name: 'Missing status'});
  await seed('catalogProducts/draft', {reviewStatus: 'draft'});
  await seed('catalogProducts/draft/variants/published', {name: 'Hidden', reviewStatus: 'published'});
  await seed('catalogProducts/draft/variants/draft', {name: 'Hidden', reviewStatus: 'draft'});
  const alice = env.authenticatedContext('alice').firestore();
  const anonymous = env.unauthenticatedContext().firestore();
  await assertSucceeds(getDoc(doc(alice, 'catalogProducts/published/variants/v1')));
  await assertFails(getDoc(doc(alice, 'catalogProducts/published/variants/draft')));
  await assertFails(getDoc(doc(alice, 'catalogProducts/published/variants/missing')));
  await assertFails(getDoc(doc(alice, 'catalogProducts/draft/variants/published')));
  await assertFails(getDoc(doc(alice, 'catalogProducts/draft/variants/draft')));
  await assertFails(getDoc(doc(anonymous, 'catalogProducts/published/variants/v1')));
});

test('T-Q13 published variants list and barcode lookup match the Flutter queries', async () => {
  const barcode = '7890000000001';
  for (const parent of ['published', 'draft']) {
    await seed(`catalogProducts/${parent}`, {reviewStatus: parent});
    await seed(`catalogProducts/${parent}/variants/visible`, {reviewStatus: 'published', barcode});
    await seed(`catalogProducts/${parent}/variants/hidden`, {reviewStatus: 'draft', barcode});
  }
  const alice = env.authenticatedContext('alice').firestore();
  const anonymous = env.unauthenticatedContext().firestore();
  const published = where('reviewStatus', '==', 'published');
  const variants = (db, parent) => collection(db, 'catalogProducts', parent, 'variants');
  const visible = variants(alice, 'published');
  const listed = await assertSucceeds(getDocs(query(visible, published)));
  if (listed.size !== 1 || listed.docs[0].id !== 'visible') {
    throw new Error('Variant list did not return exactly the published variant');
  }
  const parents = await assertSucceeds(getDocs(query(collection(alice, 'catalogProducts'), published)));
  if (parents.size !== 1 || parents.docs[0].id !== 'published') {
    throw new Error('Barcode lookup did not select exactly the published parent');
  }
  const found = await assertSucceeds(getDocs(query(
    collection(parents.docs[0].ref, 'variants'), published, where('barcode', '==', barcode), limit(2),
  )));
  if (found.size !== 1 || found.docs[0].id !== 'visible') {
    throw new Error('Barcode lookup did not return exactly the published variant');
  }
  await assertFails(getDocs(query(variants(alice, 'draft'), published)));
  await assertFails(getDocs(visible));
  await assertFails(getDocs(query(variants(anonymous, 'published'), published)));
});

test('catalog candidates are private and cannot be deleted by clients', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const ref = doc(alice, 'users/alice/catalogCandidates/c1');
  await assertSucceeds(setDoc(ref, {name: 'Candidate', reviewStatus: 'pending'}));
  await assertSucceeds(getDoc(ref));
  await assertFails(getDoc(doc(bob, 'users/alice/catalogCandidates/c1')));
  await assertFails(deleteDoc(ref));
});

test('A02 invites allow scoped sender and verified recipient operations but not direct acceptance', async () => {
  const sender = env.authenticatedContext('alice').firestore();
  const receiver = env.authenticatedContext('bob', {email: 'bob@example.test', email_verified: true}).firestore();
  const unverified = env.authenticatedContext('bob', {email: 'bob@example.test', email_verified: false}).firestore();
  const outsider = env.authenticatedContext('eve', {email: 'eve@example.test', email_verified: true}).firestore();
  const wallet = {id: 'home', type: 'shared', ownerId: 'alice', memberIds: ['alice'],
    name: 'Nós', balance: 0, createdAt: 't0', updatedAt: 't0'};
  await assertFails(setDoc(doc(sender, 'wallets/home'), {...wallet, memberIds: ['alice', 'bob']}));
  await assertFails(setDoc(doc(sender, 'wallets/home'), {...wallet, balance: 1}));
  await assertSucceeds(setDoc(doc(sender, 'wallets/home'), wallet));
  const invite = {id: 'invite', walletId: 'home', inviterUserId: 'alice', invitedEmail: 'bob@example.test',
    invitedUserId: '', status: 'pending', createdAt: 't0', updatedAt: 't0', acceptedAt: null, expiresAt: null};
  const at = db => doc(db, 'partnerInvites/invite');
  await assertFails(setDoc(at(outsider), {...invite, inviterUserId: 'eve'}));
  await assertFails(setDoc(at(sender), {...invite, acceptedAt: 't0'}));
  await assertSucceeds(setDoc(at(sender), invite));
  const sent = db => getDocs(query(collection(db, 'partnerInvites'),
    where('inviterUserId', '==', 'alice'), orderBy('createdAt', 'desc')));
  const received = db => getDocs(query(collection(db, 'partnerInvites'),
    where('invitedEmail', '==', 'bob@example.test'), where('status', '==', 'pending')));
  assert.equal((await assertSucceeds(sent(sender))).size, 1);
  assert.equal((await assertSucceeds(received(receiver))).size, 1);
  await assertFails(sent(outsider));
  await assertFails(received(outsider));
  await assertFails(received(unverified));
  await assertFails(getDocs(collection(receiver, 'partnerInvites')));
  await assertFails(updateDoc(at(receiver), {status: 'accepted', invitedUserId: 'bob', updatedAt: 't1'}));
  await assertFails(updateDoc(at(sender), {status: 'cancelled', walletId: 'other', updatedAt: 't1'}));
  await assertSucceeds(updateDoc(at(receiver), {status: 'declined', updatedAt: 't1'}));
  await assertFails(updateDoc(at(sender), {status: 'cancelled', updatedAt: 't2'}));
  await seed('partnerInvites/invite', invite);
  await assertSucceeds(updateDoc(at(sender), {status: 'cancelled', updatedAt: 't1'}));
  await assertFails(deleteDoc(at(sender)));
});

test('A02 principal consumer profiles are private and never claim global legacy entries', async () => {
  await seed('users/alice/wallets/principal', {ownerId: 'alice', type: 'individual'});
  await seed('users/bob/wallets/principal', {ownerId: 'bob', type: 'individual'});
  await seed('consumers/principal_owner', {id: 'principal_owner', walletId: 'principal', name: 'Legado'});
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const anonymous = env.unauthenticatedContext().firestore();
  const id = 'orbit-solo-v1:YWxpY2U:owner';
  const path = `users/alice/consumers/${id}`;
  const row = {id, walletId: 'principal', name: 'Eu', type: 'person', isActive: true, createdAt: 't0'};
  assert.equal((await assertSucceeds(getDocs(collection(alice, 'users/alice/consumers')))).size, 0);
  await assertFails(setDoc(doc(bob, path), row));
  await assertFails(setDoc(doc(alice, path), {...row, walletId: 'other'}));
  await assertSucceeds(setDoc(doc(alice, path), row));
  assert.equal((await assertSucceeds(getDocs(collection(alice, 'users/alice/consumers')))).size, 1);
  assert.equal((await assertSucceeds(getDocs(collection(bob, 'users/bob/consumers')))).size, 0);
  await assertFails(getDoc(doc(bob, path)));
  await assertFails(getDoc(doc(anonymous, path)));
  await assertFails(getDocs(collectionGroup(alice, 'consumers')));
  await assertFails(getDoc(doc(alice, 'consumers/principal_owner')));
  await assertFails(updateDoc(doc(alice, path), {walletId: 'other'}));
  await assertFails(updateDoc(doc(alice, path), {createdAt: 't1'}));
  await assertSucceeds(updateDoc(doc(alice, path), {isActive: false}));
  await assertFails(deleteDoc(doc(alice, path)));
  await seed('personalFinancialResets/alice', {status: 'running'});
  await assertFails(updateDoc(doc(alice, path), {name: 'Outro'}));
});

test('A02 first-login product memory is readable only by its owner', async () => {
  const path = 'users/alice/products';
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const anonymous = env.unauthenticatedContext().firestore();
  assert.equal((await assertSucceeds(getDocs(collection(alice, path)))).size, 0);
  await seed(`${path}/p`, {id: 'p', name: 'Produto aprendido'});
  const observationPath = `${path}/p/priceHistory/p_purchase-1`;
  const observation = {
    id: 'p_purchase-1', productId: 'p', purchaseId: 'purchase-1',
    purchasedAt: '2026-12-01T00:00:00.000Z', unitPrice: 10, quantity: 1,
  };
  await seed(observationPath, observation);
  assert.equal((await assertSucceeds(getDocs(collection(alice, path)))).size, 1);
  await assertSucceeds(getDoc(doc(alice, `${path}/p`)));
  await assertFails(getDocs(collection(bob, path)));
  await assertFails(getDoc(doc(bob, `${path}/p`)));
  await assertFails(getDocs(collection(anonymous, path)));
  await assertFails(getDocs(collectionGroup(alice, 'products')));
  assert.equal((await assertSucceeds(getDocs(collection(alice, `${path}/p/priceHistory`)))).size, 1);
  await assertSucceeds(getDoc(doc(alice, observationPath)));
  await assertFails(getDocs(collection(bob, `${path}/p/priceHistory`)));
  await assertFails(getDoc(doc(bob, observationPath)));
  await assertFails(getDoc(doc(anonymous, observationPath)));
  await assertFails(getDocs(collectionGroup(alice, 'priceHistory')));
  await assertFails(setDoc(doc(alice, `${path}/p/priceHistory/new`), {id: 'new'}));
  await assertFails(setDoc(doc(bob, `${path}/p/priceHistory/p_purchase-2`), {
    ...observation, id: 'p_purchase-2', purchaseId: 'purchase-2',
  }));
  await assertFails(setDoc(doc(alice, `${path}/p/priceHistory/wrong`), {
    ...observation, id: 'wrong', purchaseId: 'purchase-2',
  }));
  await assertSucceeds(setDoc(doc(alice, `${path}/p/priceHistory/p_purchase-2`), {
    ...observation, id: 'p_purchase-2', purchaseId: 'purchase-2',
  }));
  await assertSucceeds(updateDoc(doc(alice, observationPath), {unitPrice: 12}));
  await assertFails(updateDoc(doc(alice, observationPath), {purchaseId: 'other'}));
  await assertFails(updateDoc(doc(alice, observationPath), {productId: 'other'}));
  await assertFails(deleteDoc(doc(alice, observationPath)));
  const product = {
    id: 'q', name: 'Produto', normalizedName: 'produto', brand: '', barcode: '',
    defaultUnit: 'un', productCategoryId: '', productCategoryName: '',
    taxonomyId: '', averagePrice: 0, lastPrice: 0, lastMerchantId: '',
    favorite: false, createdAt: '2026-12-01T00:00:00.000Z',
    updatedAt: '2026-12-01T00:00:00.000Z',
  };
  await assertFails(setDoc(doc(alice, `${path}/q`), {id: 'q'}));
  await assertFails(setDoc(doc(bob, `${path}/q`), product));
  await assertSucceeds(setDoc(doc(alice, `${path}/q`), product));
  await assertSucceeds(updateDoc(doc(alice, `${path}/q`), {lastPrice: 12}));
  await assertFails(updateDoc(doc(alice, `${path}/q`), {createdAt: 'other'}));
  await assertFails(updateDoc(doc(alice, `${path}/q`), {id: 'other'}));
  await assertFails(deleteDoc(doc(alice, `${path}/p`)));
  await seed('personalFinancialResets/alice', {status: 'running'});
  await assertFails(updateDoc(doc(alice, `${path}/q`), {lastPrice: 13}));
  await assertFails(updateDoc(doc(alice, observationPath), {unitPrice: 13}));
});

test('A02 merchant search reads only the current user private memory', async () => {
  const path = 'users/alice/merchant_memory/store-1';
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const anonymous = env.unauthenticatedContext().firestore();
  await seed(path, {
    merchantId: 'store-1', merchantName: 'Loja', timesVisited: 1,
    totalSpent: 10, averageTicket: 10,
    lastPurchaseAt: '2026-12-01T00:00:00.000Z', lastProducts: ['Item'],
  });
  assert.equal((await assertSucceeds(getDocs(collection(alice, 'users/alice/merchant_memory')))).size, 1);
  await assertSucceeds(getDoc(doc(alice, path)));
  await assertFails(getDoc(doc(bob, path)));
  await assertFails(getDocs(collection(bob, 'users/alice/merchant_memory')));
  await assertFails(getDoc(doc(anonymous, path)));
  await assertFails(getDocs(collectionGroup(alice, 'merchant_memory')));
  await assertFails(setDoc(doc(alice, 'users/alice/merchant_memory/new'), {merchantId: 'new'}));
  await assertFails(updateDoc(doc(alice, path), {totalSpent: 20}));
  await assertFails(deleteDoc(doc(alice, path)));
});

test('A02 consumer profiles require canonical wallet access and keep identity immutable', async () => {
  await seed('wallets/home', {type: 'shared', ownerId: 'alice', memberIds: ['alice', 'bob']});
  await seed('wallets/solo', {type: 'individual', ownerId: 'alice', memberIds: ['alice', 'bob']});
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const outsider = env.authenticatedContext('eve').firestore();
  const profile = {id: 'home_owner', walletId: 'home', name: 'Eu', type: 'person', isActive: true, createdAt: 't0'};
  const at = db => doc(db, 'consumers/home_owner');
  const list = (db, walletId) => getDocs(query(collection(db, 'consumers'), where('walletId', '==', walletId)));
  await assertFails(setDoc(at(outsider), profile));
  await assertFails(setDoc(at(alice), {...profile, walletId: 'principal'}));
  await assertFails(setDoc(at(alice), {...profile, email: 'private@example.test'}));
  await assertSucceeds(setDoc(at(alice), profile));
  assert.equal((await assertSucceeds(list(bob, 'home'))).size, 1);
  await assertSucceeds(updateDoc(at(bob), {isActive: false, updatedAt: 't1'}));
  await assertFails(updateDoc(at(alice), {walletId: 'solo'}));
  await assertFails(updateDoc(at(alice), {createdAt: 't2'}));
  await assertFails(getDocs(collection(alice, 'consumers')));
  await assertFails(getDoc(at(outsider)));
  await assertFails(deleteDoc(at(alice)));
  await seed('consumers/solo_owner', {...profile, id: 'solo_owner', walletId: 'solo'});
  await assertSucceeds(list(alice, 'solo'));
  await assertFails(list(bob, 'solo'));
  await seed('wallets/home', {type: 'shared', ownerId: 'alice', memberIds: ['alice']});
  await assertFails(list(bob, 'home'));
});

test('A02 budget reads stay in scope and do not authorize unrelated writes', async () => {
  const wallet = {type: 'shared', ownerId: 'alice', memberIds: ['alice', 'bob']};
  await seed('wallets/home', wallet);
  await seed('wallets/individual', {...wallet, type: 'individual'});
  await seed('users/alice/budgets/solo', {walletId: 'principal', limitAmount: 200});
  await seed('wallets/home/budgets/shared', {walletId: 'home', limitAmount: 300});
  await seed('wallets/individual/budgets/private', {walletId: 'individual', limitAmount: 900});
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const external = env.authenticatedContext('eve').firestore();
  const anonymous = env.unauthenticatedContext().firestore();
  const list = (db, prefix) => getDocs(collection(db, `${prefix}/budgets`));
  const shared = db => doc(db, 'wallets/home/budgets/shared');
  assert.equal((await assertSucceeds(list(alice, 'users/alice'))).size, 1);
  await assertSucceeds(getDoc(doc(alice, 'users/alice/budgets/solo')));
  assert.equal((await assertSucceeds(list(alice, 'wallets/home'))).size, 1);
  assert.equal((await assertSucceeds(list(bob, 'wallets/home'))).size, 1);
  await assertSucceeds(getDoc(shared(bob)));
  await assertFails(list(bob, 'users/alice'));
  await assertFails(list(bob, 'wallets/individual'));
  await assertFails(list(external, 'wallets/home'));
  await assertFails(getDoc(shared(anonymous)));
  await assertFails(getDocs(collectionGroup(alice, 'budgets')));
  await assertFails(setDoc(doc(alice, 'users/alice/budgets/new'), {limitAmount: 1}));
  await assertFails(updateDoc(shared(alice), {limitAmount: 1}));
  await assertFails(deleteDoc(shared(bob)));
  await seed('wallets/home', {...wallet, memberIds: ['alice']});
  await assertFails(list(bob, 'wallets/home'));
  await assertFails(getDoc(shared(bob)));
});

test('A02 only the current author can mutate a shared budget, even when not the wallet owner', async () => {
  const wallet = {type: 'shared', ownerId: 'alice', memberIds: ['alice', 'bob', 'carol']};
  await seed('wallets/home', wallet);
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const carol = env.authenticatedContext('carol').firestore();
  const outsider = env.authenticatedContext('eve').firestore();
  const path = 'wallets/home/budgets/b';
  const row = {id: 'b', walletId: 'home', category: 'Alimentação',
    month: '2026-12-01T00:00:00.000Z', limitAmount: 150, createdByUserId: 'bob',
    status: 'active', createdAt: 't0', updatedAt: 't0', isRecurring: true,
    recurrenceEndMonth: null};
  await assertFails(setDoc(doc(alice, path), row));
  await assertFails(setDoc(doc(outsider, path), {...row, createdByUserId: 'eve'}));
  await assertFails(setDoc(doc(bob, path), {...row, walletId: 'other'}));
  await assertSucceeds(setDoc(doc(bob, path), row));
  await assertSucceeds(getDoc(doc(alice, path)));
  for (const actor of [alice, carol]) {
    await assertFails(updateDoc(doc(actor, path), {limitAmount: 200}));
    await assertFails(updateDoc(doc(actor, path), {status: 'archived'}));
    await assertFails(deleteDoc(doc(actor, path)));
  }
  const authored = doc(bob, path);
  await assertFails(updateDoc(authored, {createdByUserId: 'alice'}));
  await assertFails(updateDoc(authored, {walletId: 'other'}));
  await assertFails(updateDoc(authored, {createdAt: 't1'}));
  await assertSucceeds(updateDoc(authored, {status: 'archived', limitAmount: 200}));
  await assertSucceeds(updateDoc(authored, {status: 'active'}));
  const forbiddenSplit = writeBatch(alice);
  forbiddenSplit.update(doc(alice, path), {recurrenceEndMonth: '2026-12-01T00:00:00.000Z'});
  forbiddenSplit.set(doc(alice, 'wallets/home/budgets/unauthorized-replacement'),
    {...row, id: 'unauthorized-replacement', createdByUserId: 'alice'});
  await assertFails(forbiddenSplit.commit());
  assert.equal((await getDoc(doc(alice, 'wallets/home/budgets/unauthorized-replacement'))).exists(), false);
  const split = writeBatch(bob);
  split.update(authored, {recurrenceEndMonth: '2026-12-01T00:00:00.000Z'});
  split.set(doc(bob, 'wallets/home/budgets/new'),
    {...row, id: 'new', month: '2027-01-01T00:00:00.000Z'});
  await assertSucceeds(split.commit());
  await seed('wallets/home', {...wallet, memberIds: ['alice', 'carol']});
  await assertFails(updateDoc(authored, {limitAmount: 250}));
  await assertFails(deleteDoc(authored));
  await assertFails(getDoc(authored));
  await seed('wallets/home', wallet);
  await assertSucceeds(deleteDoc(authored));
});

test('A02 Solo budget writes validate owner, immutable fields and reset lock', async () => {
  await seed('users/alice/wallets/principal', {balance: 10});
  await seed('wallets/solo', {type: 'individual', ownerId: 'alice'});
  await seed('wallets/foreign', {type: 'individual', ownerId: 'bob'});
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const path = 'users/alice/budgets/b';
  const ref = doc(alice, path);
  const row = {id: 'b', walletId: 'principal', category: 'Alimentação',
    month: '2026-12-01T00:00:00.000Z', limitAmount: 150, createdByUserId: 'alice',
    status: 'active', createdAt: 't0', updatedAt: 't0', isRecurring: true,
    recurrenceEndMonth: null};
  await assertFails(setDoc(doc(bob, path), row));
  await assertFails(setDoc(ref, {...row, walletId: 'foreign'}));
  await assertFails(setDoc(ref, {...row, createdByUserId: 'bob'}));
  await assertFails(setDoc(ref, {...row, limitAmount: -1}));
  await assertFails(setDoc(ref, {...row, limitAmount: Infinity}));
  await assertFails(setDoc(ref, {...row, balance: 10}));
  await assertSucceeds(setDoc(ref, row));
  await assertSucceeds(updateDoc(ref, {limitAmount: 200, updatedAt: 't1'}));
  await assertFails(updateDoc(ref, {walletId: 'solo'}));
  await assertFails(updateDoc(ref, {createdAt: 't1'}));
  await assertFails(updateDoc(ref, {createdByUserId: 'bob'}));
  await seed('personalFinancialResets/alice', {status: 'running'});
  await assertFails(updateDoc(ref, {limitAmount: 250}));
  await assertFails(deleteDoc(ref));
  await assertFails(setDoc(doc(alice, 'users/alice/budgets/new'), {...row, id: 'new', walletId: 'solo'}));
  await seed('personalFinancialResets/alice', {status: 'completed'});
  await assertSucceeds(setDoc(doc(alice, 'users/alice/budgets/new'), {...row, id: 'new', walletId: 'solo'}));
  await assertSucceeds(deleteDoc(ref));
});

test('A02 financial reads match Solo and shared transaction and purchase queries without collection groups', async () => {
  const start = '2026-12-01T00:00:00.000Z', end = '2026-12-31T23:59:59.000Z';
  await seed('wallets/home', {type: 'shared', ownerId: 'alice', memberIds: ['alice', 'bob']});
  await seed('wallets/private', {type: 'individual', ownerId: 'alice', memberIds: ['alice', 'bob']});
  for (const path of ['users/alice', 'wallets/home', 'wallets/private']) {
    await seed(`${path}/transactions/t`, {date: start, value: 20, financialStatus: 'settled'});
    await seed(`${path}/purchases/p`, {purchaseDate: start, walletId: 'home', merchantId: 'shop'});
  }
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const outsider = env.authenticatedContext('eve').firestore();
  const anonymous = env.unauthenticatedContext().firestore();
  const entries = (db, prefix) => getDocs(query(collection(db, `${prefix}/transactions`), orderBy('date', 'desc')));
  const purchases = (db, prefix, ...filters) => getDocs(query(
    collection(db, `${prefix}/purchases`), ...filters, orderBy('purchaseDate', 'desc'),
  ));
  assert.equal((await assertSucceeds(entries(alice, 'users/alice'))).size, 1);
  assert.equal((await assertSucceeds(entries(alice, 'wallets/home'))).size, 1);
  assert.equal((await assertSucceeds(entries(bob, 'wallets/home'))).size, 1);
  await assertSucceeds(getDoc(doc(bob, 'wallets/home/purchases/p')));
  await assertSucceeds(purchases(bob, 'wallets/home'));
  await assertSucceeds(purchases(alice, 'users/alice', where('merchantId', '==', 'shop')));
  await assertSucceeds(purchases(alice, 'users/alice', where('walletId', '==', 'home')));
  await assertSucceeds(purchases(alice, 'users/alice', where('walletId', '==', 'home'),
    where('purchaseDate', '>=', start), where('purchaseDate', '<=', end)));
  await assertSucceeds(purchases(bob, 'wallets/home', where('purchaseDate', '>=', start),
    where('purchaseDate', '<=', end)));
  await assertFails(entries(bob, 'users/alice'));
  await assertFails(purchases(bob, 'users/alice'));
  await assertFails(entries(bob, 'wallets/private'));
  await assertFails(entries(outsider, 'wallets/home'));
  await assertFails(purchases(anonymous, 'wallets/home'));
  await assertFails(getDocs(collectionGroup(alice, 'transactions')));
  await assertFails(getDocs(collectionGroup(alice, 'purchases')));
  await assertFails(updateDoc(doc(alice, 'users/alice/transactions/t'), {value: 99}));
  await assertFails(deleteDoc(doc(bob, 'wallets/home/purchases/p')));
  await seed('wallets/home', {type: 'shared', ownerId: 'alice', memberIds: ['alice']});
  await assertFails(entries(bob, 'wallets/home'));
  await assertFails(getDoc(doc(bob, 'wallets/home/purchases/p')));
});

test('T-F02 financial, card, settlement, and purchase writes are backend-only', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  for (const path of [
    'financialOperations/op-1',
    'creditCards/card-1',
    'users/alice/transactions/tx-1',
    'users/alice/settlements/set-1',
    'users/alice/purchases/pur-1',
  ]) {
    await assertFails(setDoc(doc(alice, path), {ownerId: 'alice', amountCents: 100}));
  }
});

test('A02 shared settlements require backend reads and writes for every actor', async () => {
  await seed('wallets/a02-home', {type: 'shared', ownerId: 'alice',
    memberIds: ['alice', 'bob']});
  await seed('wallets/a02-home/settlements/set-1', {id: 'set-1',
    walletId: 'a02-home', fromMemberId: 'bob', toMemberId: 'alice',
    status: 'pending', amount: 12.34, amountCents: 1234});
  for (const uid of ['alice', 'bob', 'outsider']) {
    const client = env.authenticatedContext(uid).firestore();
    const target = doc(client, 'wallets/a02-home/settlements/set-1');
    await assertFails(getDoc(target));
    await assertFails(getDocs(collection(client, 'wallets/a02-home/settlements')));
    await assertFails(setDoc(target, {amount: 0}, {merge: true}));
    await assertFails(updateDoc(target, {amount: 0}));
    await assertFails(deleteDoc(target));
  }
});

test('Q-05 candidate rules deny direct deletion of linked and unresolved history', async () => {
  await seed('wallets/q05-home', {type: 'shared', ownerId: 'alice', memberIds: ['alice', 'bob']});
  const records = [
    ['creditCards/q05', {ownerMemberId: 'alice'}],
    ['creditCards/q05/charges/linked', {transactionId: 'linked'}],
    ['creditCards/q05/charges/unresolved', {transactionId: 'unresolved'}],
    ['creditCards/q05/invoices/month', {ownerMemberId: 'alice'}],
    ['users/alice/transactions/linked', {paymentSourceId: 'q05'}],
    ['wallets/q05-home/transactions/shared', {paymentSourceId: 'q05'}],
    ['users/alice/purchases/linked', {transactionId: 'linked'}],
    ['wallets/q05-home/purchases/unresolved', {transactionId: 'unresolved'}],
  ];
  for (const [path, data] of records) await seed(path, data);
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  await Promise.all(records.map(([path]) => assertFails(deleteDoc(doc(alice, path)))));
  await assertFails(deleteDoc(doc(bob, 'wallets/q05-home/transactions/shared')));
  await env.withSecurityRulesDisabled(async context => {
    const admin = context.firestore();
    for (const [path, data] of records) {
      const saved = await getDoc(doc(admin, path));
      if (!saved.exists() || JSON.stringify(saved.data()) !== JSON.stringify(data)) {
        throw new Error(`Q-05 changed history at ${path}`);
      }
    }
  });
});

test('Q-05 clients cannot create or promote card provenance', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  const forged = {ownerMemberId: 'alice', state: 'active', historyCompleteness: 'complete'};
  await assertFails(setDoc(doc(alice, 'cardLifecycle/forged'), forged));
  await assertFails(setDoc(doc(alice, 'creditCards/forged'), forged));
  await seed('cardLifecycle/backend-card', {...forged, historyCompleteness: 'unverified'});
  await assertFails(getDoc(doc(alice, 'cardLifecycle/backend-card')));
  await assertFails(updateDoc(doc(alice, 'cardLifecycle/backend-card'), {historyCompleteness: 'complete'}));
});

test('Q-05 reconciliation checkpoints are private even to the wallet owner', async () => {
  const path = 'cardAccessReconciliations/q05-home';
  await seed('wallets/q05-home', {type: 'shared', ownerId: 'alice', memberIds: ['alice']});
  await seed(path, {generation: 'synthetic', status: 'pending'});
  const alice = env.authenticatedContext('alice').firestore();
  const ref = doc(alice, path);
  await assertFails(getDoc(ref));
  await assertFails(updateDoc(ref, {status: 'applied'}));
  await assertFails(deleteDoc(ref));
});

test('Q-05 owner reset lock cannot be created or cleared by the client', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  const ref = doc(alice, 'personalFinancialResets/alice');
  await assertFails(setDoc(ref, {status: 'running'}));
  await seed('personalFinancialResets/alice', {status: 'running'});
  await assertFails(getDoc(ref));
  await assertFails(updateDoc(ref, {status: 'completed'}));
  await assertFails(deleteDoc(ref));
});

test('A02 shared reset requests remain inaccessible to every client', async () => {
  await seed('wallets/shared-reset', {
    type: 'shared', ownerId: 'alice', memberIds: ['alice', 'bob'],
  });
  const path = 'wallets/shared-reset/resetRequests/request-1';
  const data = {walletId: 'shared-reset', status: 'pending', confirmedBy: ['alice']};
  await seed(path, data);
  for (const context of [
    env.authenticatedContext('alice'),
    env.authenticatedContext('bob'),
    env.authenticatedContext('outsider'),
    env.unauthenticatedContext(),
  ]) {
    const db = context.firestore();
    const ref = doc(db, path);
    await assertFails(getDoc(ref));
    await assertFails(getDocs(collection(db, 'wallets/shared-reset/resetRequests')));
    await assertFails(setDoc(doc(db, 'wallets/shared-reset/resetRequests/new'), data));
    await assertFails(updateDoc(ref, {status: 'approved'}));
    await assertFails(deleteDoc(ref));
  }
});

test('Q-05 active owner reset freezes Solo writes without freezing another owner', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const mine = doc(alice, 'household_tasks/mine');
  await assertSucceeds(setDoc(mine, taskRow('mine', {scopeId: 'user:alice', scope: 'personal'})));
  await seed('personalFinancialResets/alice', {status: 'running'});
  await assertSucceeds(getDoc(mine));
  await assertFails(setDoc(doc(alice, 'household_tasks/new'), taskRow('new', {scopeId: 'user:alice', scope: 'personal'})));
  await assertFails(updateDoc(mine, {title: 'changed', updatedAt: T1}));
  await assertFails(deleteDoc(mine));
  await assertSucceeds(setDoc(doc(bob, 'household_tasks/bob'), taskRow('bob', {scopeId: 'user:bob', scope: 'personal'})));
  await seed('personalFinancialResets/alice', {status: 'completed'});
  await assertSucceeds(updateDoc(mine, {title: 'changed', updatedAt: T2}));
  await assertSucceeds(deleteDoc(mine));
});

test('Q-05 purchase links and item command records cannot be supplied by clients', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  const evidencePath = 'purchaseFinancialBindings/receipt-proof';
  const commandPath = `${evidencePath}/itemCommands/command`;
  for (const path of [evidencePath, commandPath]) {
    const reference = doc(alice, path);
    await assertFails(setDoc(reference, {status: 'proven', uid: 'alice'}));
    await seed(path, {status: 'backend', uid: 'alice'});
    await assertFails(getDoc(reference));
    await assertFails(updateDoc(reference, {status: 'proven'}));
    await assertFails(deleteDoc(reference));
  }
});

test('administrative catalog collections are inaccessible to clients', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(getDoc(doc(alice, 'catalogReviewQueue/r1')));
  await assertFails(setDoc(doc(alice, 'catalogReviewQueue/r1'), {status: 'approved'}));
  await assertFails(getDoc(doc(alice, 'catalogModerationAudit/a1')));
});

test('1B reopen writes completed → pending with one append-only history entry', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_tasks/done', taskRow('done', {
    status: 'completed', completedAt: T0, completedByUserId: 'bob',
  }));
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const outsider = env.authenticatedContext('mallory').firestore();
  const at = (n) => `2026-11-21T1${n}:00:00.000Z`;
  const taskChange = (n, actor, overrides = {}) => ({
    status: 'pending', completedAt: null, completedByUserId: null,
    reopenCount: n, reopenedAt: at(n), reopenedByUserId: actor, updatedAt: at(n), ...overrides,
  });
  const entry = (n, actor, previous, overrides = {}) => ({
    id: `reopen_done_${n}`, taskId: 'done', scopeId: 'home', type: 'reopened', sequence: n,
    previousCompletedAt: previous.at, previousCompletedByUserId: previous.by,
    actorUserId: actor, createdAt: at(n), ...overrides,
  });
  const reopen = (db, n, actor, previous, task = {}, history = {}) => {
    const event = entry(n, actor, previous, history);
    const batch = writeBatch(db);
    batch.update(doc(db, 'household_tasks/done'), taskChange(n, actor, task));
    batch.set(doc(db, `household_task_events/${event.id}`), event);
    return batch.commit();
  };
  const first = {at: T0, by: 'bob'};
  // Neither half alone is accepted.
  await assertFails(updateDoc(doc(alice, 'household_tasks/done'), taskChange(1, 'alice')));
  await assertFails(setDoc(doc(alice, 'household_task_events/reopen_done_1'), entry(1, 'alice', first)));
  for (const [task, history] of [
    [{reopenCount: 2}, {id: 'reopen_done_2', sequence: 2}],
    [{reopenedByUserId: 'bob'}, {}],
    [{}, {actorUserId: 'bob'}],
    [{completedAt: T0}, {}],
    [{completedByUserId: 'bob'}, {}],
    [{}, {previousCompletedByUserId: 'alice'}],
    [{}, {previousCompletedAt: T1}],
    [{}, {createdAt: T3}],
    [{reopenedAt: '2026-11-21T11:00:00.000'}, {createdAt: '2026-11-21T11:00:00.000'}],
    [{}, {type: 'completed'}],
    [{}, {extra: true}],
  ]) await assertFails(reopen(alice, 1, 'alice', first, task, history));
  await assertFails(reopen(outsider, 1, 'mallory', first));
  await assertSucceeds(reopen(alice, 1, 'alice', first));
  // Completing again, then a second reopen appends a second entry.
  const second = {at: at(2), by: 'bob'};
  await assertSucceeds(updateDoc(doc(bob, 'household_tasks/done'), {
    status: 'completed', completedAt: second.at, completedByUserId: 'bob', updatedAt: at(2),
  }));
  // Re-using entry #1 (or skipping to #3) is rejected.
  await assertFails(reopen(bob, 1, 'bob', second, {reopenCount: 2}));
  await assertFails(reopen(bob, 3, 'bob', second));
  await assertSucceeds(reopen(bob, 3, 'bob', second, {reopenCount: 2}, {
    id: 'reopen_done_2', sequence: 2,
  }));
  const history = await getDocs(query(collection(alice, 'household_task_events'),
    where('scopeId', '==', 'home'), where('taskId', '==', 'done')));
  assert.equal(history.size, 2);
  const byId = Object.fromEntries(history.docs.map((snapshot) => [snapshot.id, snapshot.data()]));
  assert.equal(byId.reopen_done_1.previousCompletedByUserId, 'bob');
  assert.equal(byId.reopen_done_1.actorUserId, 'alice');
  assert.equal(byId.reopen_done_2.previousCompletedAt, second.at);
  // History is append-only and private to the scope.
  await assertFails(setDoc(doc(alice, 'household_task_events/reopen_done_1'),
    entry(1, 'alice', first, {previousCompletedByUserId: 'alice'})));
  await assertFails(deleteDoc(doc(alice, 'household_task_events/reopen_done_1')));
  await assertFails(getDocs(query(collection(outsider, 'household_task_events'),
    where('scopeId', '==', 'home'))));
});

test('1B task status transitions follow the approved table', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice']});
  await seed('household_tasks/pending', taskRow('pending'));
  await seed('household_tasks/cancelled', taskRow('cancelled', {status: 'cancelled'}));
  await seed('household_tasks/completed', taskRow('completed', {
    status: 'completed', completedAt: T0, completedByUserId: 'alice',
  }));
  const alice = env.authenticatedContext('alice').firestore();
  for (const [id, change] of [
    ['cancelled', {status: 'pending'}],
    ['cancelled', {status: 'completed', completedAt: T1, completedByUserId: 'alice'}],
    ['completed', {status: 'cancelled'}],
    ['completed', {status: 'pending', completedAt: null, completedByUserId: null}],
    ['pending', {reopenCount: 1}],
    ['pending', {reopenedByUserId: 'alice', reopenedAt: T1}],
  ]) await assertFails(updateDoc(doc(alice, `household_tasks/${id}`), {...change, updatedAt: T1}));
  await assertFails(setDoc(doc(alice, 'household_tasks/born-reopened'),
    taskRow('born-reopened', {reopenCount: 1})));
  await assertSucceeds(updateDoc(doc(alice, 'household_tasks/completed'), {notes: 'Edited', updatedAt: T1}));
  await assertSucceeds(updateDoc(doc(alice, 'household_tasks/pending'), {
    status: 'completed', completedAt: T1, completedByUserId: 'alice', updatedAt: T1,
  }));
  // Removing a pending follow-up during a reopen is an ordinary member delete.
  await assertSucceeds(deleteDoc(doc(alice, 'household_tasks/cancelled')));
});

test('1B minimum version gate refuses household writes from older builds', async () => {
  await seed('households/home', {status: 'active', memberIds: ['alice', 'bob']});
  await seed('household_lists/list-1', listRow('list-1'));
  await seed('household_tasks/existing', taskRow('existing', {clientBuild: 3}));
  const alice = env.authenticatedContext('alice').firestore();
  const anonymous = env.unauthenticatedContext().firestore();
  // Without appConfig/minimumVersion nothing is blocked (transition state).
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/no-config'), taskRow('no-config')));
  await seed('appConfig/minimumVersion', {minBuild: 3});
  for (const [path, row] of [
    ['household_tasks/old', taskRow('old', {clientBuild: 2})],
    ['household_tasks/unknown', taskRow('unknown')],
    ['household_tasks/text', taskRow('text', {clientBuild: '9'})],
    ['household_routines/old', routineRow('old', {clientBuild: 2})],
    ['household_lists/old', listRow('old', {clientBuild: 2})],
    ['household_list_items/old', listItem('old', {clientBuild: 2})],
  ]) await assertFails(setDoc(doc(alice, path), row));
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/current'), taskRow('current', {clientBuild: 3})));
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/newer'), taskRow('newer', {clientBuild: 4})));
  await assertSucceeds(setDoc(doc(alice, 'household_list_items/current'), listItem('current', {clientBuild: 3})));
  await assertFails(updateDoc(doc(alice, 'household_tasks/existing'), {title: 'Old app', clientBuild: 2, updatedAt: T1}));
  // Older builds rewrite the whole document (set) without clientBuild.
  await assertFails(setDoc(doc(alice, 'household_tasks/existing'),
    taskRow('existing', {title: 'Old app rewrite', updatedAt: T1})));
  await assertSucceeds(updateDoc(doc(alice, 'household_tasks/existing'), {title: 'New app', clientBuild: 3, updatedAt: T2}));
  // Purchase history is gated too.
  await seed('household_list_items/item-1', listItem('item-1', {clientBuild: 3}));
  const oldPurchase = writeBatch(alice);
  oldPurchase.update(doc(alice, 'household_list_items/item-1'), {
    status: 'purchased', completedAt: T1, completedBy: 'alice', updatedAt: T1, clientBuild: 2,
  });
  oldPurchase.set(doc(alice, 'household_list_purchase_events/old'), eventRow('old', {clientBuild: 2}));
  await assertFails(oldPurchase.commit());
  // Deletes carry no data and are not gated (documented limitation).
  await assertSucceeds(deleteDoc(doc(alice, 'household_tasks/no-config')));
  // A malformed minBuild never blocks.
  await seed('appConfig/minimumVersion', {minBuild: '3'});
  await assertSucceeds(setDoc(doc(alice, 'household_tasks/malformed'), taskRow('malformed', {clientBuild: 1})));
  // The config is readable by signed-in users and never writable by clients.
  await assertSucceeds(getDoc(doc(alice, 'appConfig/minimumVersion')));
  await assertFails(getDoc(doc(anonymous, 'appConfig/minimumVersion')));
  await assertFails(setDoc(doc(alice, 'appConfig/minimumVersion'), {minBuild: 1}));
  await assertFails(getDocs(collection(alice, 'appConfig')));
});

test('A02 an active owner reset also freezes that owner Solo reopen history', async () => {
  await seed('household_tasks/solo-done', taskRow('solo-done', {
    scopeId: 'user:alice', scope: 'personal', status: 'completed', completedAt: T0, completedByUserId: 'alice',
  }));
  const alice = env.authenticatedContext('alice').firestore();
  const reopen = () => {
    const batch = writeBatch(alice);
    batch.update(doc(alice, 'household_tasks/solo-done'), {
      status: 'pending', completedAt: null, completedByUserId: null,
      reopenCount: 1, reopenedAt: T1, reopenedByUserId: 'alice', updatedAt: T1,
    });
    batch.set(doc(alice, 'household_task_events/reopen_solo-done_1'), {
      id: 'reopen_solo-done_1', taskId: 'solo-done', scopeId: 'user:alice', type: 'reopened', sequence: 1,
      previousCompletedAt: T0, previousCompletedByUserId: 'alice', actorUserId: 'alice', createdAt: T1,
    });
    return batch.commit();
  };
  await seed('personalFinancialResets/alice', {status: 'running'});
  await assertFails(reopen());
  await seed('personalFinancialResets/alice', {status: 'completed'});
  await assertSucceeds(reopen());
});
