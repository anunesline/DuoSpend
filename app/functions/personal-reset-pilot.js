'use strict';

const {fingerprint} = require('./financial-ledger');

const VERSION = 'solo-standalone-tasks-v1';
const MULTI_VERSION = 'solo-tasks-routines-v2';
const LIST_VERSION = 'solo-tasks-routines-empty-lists-v3';
// v4 (A02/1B): v3 plus the 1B fields (clientBuild, task reopen counters) and
// the Solo reopen history (household_task_events in scope user:<uid>). Only
// the caller's own Solo data is classified; shared (household:) history and
// other members' data are never read for deletion.
const HISTORY_VERSION = 'solo-tasks-routines-lists-history-v4';
// v5 (A02, approved 2026-12-15): v4 plus the caller's Solo lists of any type
// with their items and manual purchase history. Anything with a financial
// link (financialReferenceId, source financialTransaction, sourceReferenceId)
// or another author/scope refuses the whole command before any deletion.
const MANUAL_LISTS_VERSION = 'solo-manual-lists-history-v5';
const MAX_TASKS = 40;
const BATCH_SIZE = 2;
const taskFields = new Set(`id scopeId scope title notes assigneeId status dueAt repeatEveryDays createdAt updatedAt
  completedAt completedByUserId listId taskCategory reminderMinutesBefore lastRemindedAt lastRemindedByUserId
  markedOverdueAt routineId routineStepIndex previousTaskId`.split(/\s+/));
const routineFields = new Set('id scopeId name steps repeatEveryDays createdAt updatedAt'.split(' '));
const stepFields = new Set(['title', 'notes', 'delayMinutes', 'assigneeId']);
const listFields = new Set('id scopeId name type status createdAt updatedAt financialReferenceId'.split(' '));
const taskFieldsV4 = new Set([...taskFields, 'reopenCount', 'reopenedAt', 'reopenedByUserId', 'clientBuild']);
const routineFieldsV4 = new Set([...routineFields, 'clientBuild']);
const listFieldsV4 = new Set([...listFields, 'clientBuild']);
const taskEventFields = new Set(`id taskId scopeId type sequence previousCompletedAt previousCompletedByUserId
  actorUserId createdAt clientBuild`.split(/\s+/));
const buildOrAbsent = value => value == null || (Number.isInteger(value) && value >= 0);
const itemFields = new Set(`id listId scopeId displayName identityKey status createdAt createdBy updatedAt
  completedAt completedBy quantity unit productId financialReferenceId clientBuild`.split(/\s+/));
const purchaseEventFields = new Set(`id itemId listId scopeId displayName identityKey purchasedAt purchasedBy
  source sourceReferenceId revertsEventId clientBuild`.split(/\s+/));
const id = value => typeof value === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(value);
const textOrNull = value => value == null || typeof value === 'string';

function isIsolatedResetEmulator(env = process.env) {
  return env.FUNCTIONS_EMULATOR === 'true' && env.GCLOUD_PROJECT === 'demo-orbit-security' &&
    /^127\.0\.0\.1:\d+$/.test(env.FIRESTORE_EMULATOR_HOST || '') &&
    /^127\.0\.0\.1:\d+$/.test(env.FIREBASE_AUTH_EMULATOR_HOST || '');
}

function standalone(task, uid, docId, fields = taskFields) {
  return task?.id === docId && task.scope === 'personal' && task.scopeId === `user:${uid}` &&
    Object.keys(task).every(key => fields.has(key)) &&
    ['listId', 'routineId', 'routineStepIndex', 'previousTaskId', 'repeatEveryDays', 'reminderMinutesBefore',
      'lastRemindedAt', 'lastRemindedByUserId'].every(key => task[key] == null) &&
    [task.assigneeId, task.completedByUserId].every(value => value == null || value === uid);
}

function standaloneRoutine(routine, uid, docId, fields = routineFields) {
  return routine?.id === docId && routine.scopeId === `user:${uid}` && routine.repeatEveryDays == null &&
    Object.keys(routine).every(key => fields.has(key)) &&
    typeof routine.name === 'string' && !!routine.name.trim() &&
    ['createdAt', 'updatedAt'].every(key => textOrNull(routine[key])) &&
    Array.isArray(routine.steps) && routine.steps.length > 0 && routine.steps.length <= 40 && routine.steps.every(step =>
      step && Object.keys(step).every(key => stepFields.has(key)) && typeof step.title === 'string' && !!step.title.trim() &&
      textOrNull(step.notes) && (step.assigneeId == null || step.assigneeId === uid) &&
      Number.isInteger(step.delayMinutes) && step.delayMinutes >= 0);
}

function standaloneV2Task(task, uid, docId, fields = taskFields) {
  return standalone(task, uid, docId, fields) && typeof task.title === 'string' && !!task.title.trim() &&
    ['notes', 'status', 'dueAt', 'createdAt', 'updatedAt', 'completedAt', 'taskCategory', 'markedOverdueAt']
      .every(key => textOrNull(task[key]));
}

function standaloneList(list, uid, docId, fields = listFields) {
  return list?.id === docId && list.scopeId === `user:${uid}` && list.type === 'general' &&
    ['active', 'archived'].includes(list.status) && list.financialReferenceId == null &&
    typeof list.name === 'string' && !!list.name.trim() && Object.keys(list).every(key => fields.has(key)) &&
    ['createdAt', 'updatedAt'].every(key => textOrNull(list[key]));
}

// v4: Solo data written by 1B builds. A reopened Solo task must have been
// reopened by its owner; any other author makes the scope inconclusive.
function standaloneV4Task(task, uid, docId) {
  return standaloneV2Task(task, uid, docId, taskFieldsV4) && buildOrAbsent(task.clientBuild) &&
    (task.reopenCount == null || (Number.isInteger(task.reopenCount) && task.reopenCount >= 0)) &&
    textOrNull(task.reopenedAt) && (task.reopenedByUserId == null || task.reopenedByUserId === uid);
}

function standaloneV4Routine(routine, uid, docId) {
  return standaloneRoutine(routine, uid, docId, routineFieldsV4) && buildOrAbsent(routine.clientBuild);
}

function standaloneV4List(list, uid, docId) {
  return standaloneList(list, uid, docId, listFieldsV4) && buildOrAbsent(list.clientBuild);
}

// Append-only reopen history of the caller's own Solo task: same scope, the
// caller as actor and as previous completer (or none), deterministic id.
function soloTaskEvent(event, uid, docId) {
  return event?.id === docId && event.scopeId === `user:${uid}` && event.type === 'reopened' &&
    Object.keys(event).every(key => taskEventFields.has(key)) && id(event.taskId) &&
    Number.isInteger(event.sequence) && event.sequence > 0 &&
    docId === `reopen_${event.taskId}_${event.sequence}` && event.actorUserId === uid &&
    (event.previousCompletedByUserId == null || event.previousCompletedByUserId === uid) &&
    textOrNull(event.previousCompletedAt) && textOrNull(event.createdAt) && buildOrAbsent(event.clientBuild);
}

// v5: any Solo list (general or shopping) without a financial reference.
function soloManualList(list, uid, docId) {
  return list?.id === docId && list.scopeId === `user:${uid}` && ['general', 'shopping'].includes(list.type) &&
    ['active', 'archived'].includes(list.status) && list.financialReferenceId == null &&
    typeof list.name === 'string' && !!list.name.trim() && Object.keys(list).every(key => listFieldsV4.has(key)) &&
    ['createdAt', 'updatedAt'].every(key => textOrNull(list[key])) && buildOrAbsent(list.clientBuild);
}

// v5: a manual Solo item: created and completed by the caller (or nobody),
// never purchased through a financial transaction.
function soloManualItem(item, uid, docId) {
  return item?.id === docId && item.scopeId === `user:${uid}` && id(item.listId) &&
    Object.keys(item).every(key => itemFields.has(key)) && ['pending', 'purchased'].includes(item.status) &&
    item.financialReferenceId == null &&
    (item.createdBy == null || item.createdBy === uid) && (item.completedBy == null || item.completedBy === uid) &&
    ['createdAt', 'updatedAt', 'completedAt', 'displayName', 'identityKey', 'unit', 'productId']
      .every(key => textOrNull(item[key])) && buildOrAbsent(item.clientBuild);
}

// v5: manual purchase history (a purchase or its reversal) by the caller,
// with no financial source or reference.
function soloManualPurchaseEvent(event, uid, docId) {
  return event?.id === docId && event.scopeId === `user:${uid}` && id(event.itemId) && id(event.listId) &&
    Object.keys(event).every(key => purchaseEventFields.has(key)) &&
    (event.source == null || event.source === 'reverted') && event.sourceReferenceId == null &&
    (event.source === 'reverted' ? id(event.revertsEventId) : event.revertsEventId == null) &&
    (event.purchasedBy == null || event.purchasedBy === uid) &&
    ['purchasedAt', 'displayName', 'identityKey'].every(key => textOrNull(event[key])) &&
    buildOrAbsent(event.clientBuild);
}

function financiallyLinked(data) {
  return data?.financialReferenceId != null || data?.sourceReferenceId != null ||
    (data?.source != null && data.source !== 'reverted');
}

// Ids planned for deletion, by kind (a reference to one of them is not a
// dependency, since it is removed by the same command).
function plannedIds(entries) {
  const byKind = {task: new Set(), list: new Set(), listItem: new Set(), purchaseEvent: new Set()};
  for (const entry of entries) byKind[entry.kind ?? 'task']?.add(entry.id);
  return byKind;
}

// References kept in the persisted plan, so every later step re-checks them
// without trusting the client.
function planRefs(kind, data) {
  if (kind === 'taskEvent') return {taskId: data.taskId};
  if (kind === 'listItem') return {listId: data.listId};
  if (kind === 'purchaseEvent') {
    return {itemId: data.itemId, listId: data.listId, source: data.source ?? null,
      revertsEventId: data.revertsEventId ?? null};
  }
  return {};
}

async function stepPersonalReset(db, uid, input) {
  if (!isIsolatedResetEmulator()) throw new Error('personal_reset_demo_only');
  const {commandId, version} = input || {};
  if (!id(uid) || !id(commandId) || ![VERSION, MULTI_VERSION, LIST_VERSION, HISTORY_VERSION, MANUAL_LISTS_VERSION].includes(version) || Object.keys(input).some(key => !['commandId', 'version'].includes(key))) {
    throw new Error('personal_reset_command_invalid');
  }
  const marker = db.doc(`personalFinancialResets/${uid}`);
  const command = marker.collection('commands').doc(commandId);
  const tasks = db.collection('household_tasks');
  const routines = db.collection('household_routines');
  const lists = db.collection('household_lists');
  const taskEvents = db.collection('household_task_events');
  const listItems = db.collection('household_list_items');
  const purchaseEvents = db.collection('household_list_purchase_events');
  const manual = version === MANUAL_LISTS_VERSION;
  const history = version === HISTORY_VERSION || manual;
  const includeLists = version === LIST_VERSION || history;
  const multi = version !== VERSION;
  // v4 plans the Solo reopen history first, so an interrupted command never
  // leaves history pointing at a task that is still listed for deletion.
  // v5 deletes, in this order: reopen history, purchase history, list items,
  // tasks, routines and lists, so nothing ever points at a deleted parent.
  const categories = manual
    ? [{kind: 'taskEvent', collection: taskEvents, eligible: soloTaskEvent},
      {kind: 'purchaseEvent', collection: purchaseEvents, eligible: soloManualPurchaseEvent},
      {kind: 'listItem', collection: listItems, eligible: soloManualItem},
      {kind: 'task', collection: tasks, eligible: standaloneV4Task},
      {kind: 'routine', collection: routines, eligible: standaloneV4Routine},
      {kind: 'list', collection: lists, eligible: soloManualList}]
    : history
    ? [{kind: 'taskEvent', collection: taskEvents, eligible: soloTaskEvent},
      {kind: 'task', collection: tasks, eligible: standaloneV4Task},
      {kind: 'routine', collection: routines, eligible: standaloneV4Routine},
      {kind: 'list', collection: lists, eligible: standaloneV4List}]
    : [{kind: 'task', collection: tasks, eligible: multi ? standaloneV2Task : standalone},
      ...(multi ? [{kind: 'routine', collection: routines, eligible: standaloneRoutine}] : []),
      ...(includeLists ? [{kind: 'list', collection: lists, eligible: standaloneList}] : [])];
  const user = db.doc(`users/${uid}`);
  const unsupported = [
    ...['transactions', 'purchases', 'accountOperations', 'accountTransfers', 'wallets', 'budgets', 'products', 'merchant_memory']
      .map(name => user.collection(name).limit(1)),
    db.collection('wallets').where('ownerId', '==', uid).limit(1),
    db.collection('wallets').where('memberIds', 'array-contains', uid).limit(1),
    db.collection('creditCards').where('ownerMemberId', '==', uid).limit(1),
    db.collection('savingsGoals').where('memberIds', 'array-contains', uid).limit(1),
    ...['consumption_events', ...(!includeLists ? ['household_lists'] : []),
      ...(!manual ? ['household_list_items', 'household_list_purchase_events'] : []), ...(!multi ? ['household_routines'] : [])]
      .map(name => db.collection(name).where('scopeId', '==', `user:${uid}`).limit(1)),
    tasks.where('scopeId', '==', uid).limit(1),
    ...(multi ? [routines.where('scopeId', '==', uid).limit(1),
      ...['actorUserId', 'paidByMemberId', 'cardUsedByMemberId', 'ownerMemberId'].map(field =>
        db.collection('financialOperations').where(field, '==', uid).limit(1))] : []),
    ...(includeLists ? [lists.where('scopeId', '==', uid).limit(1),
      ...['previousFinancialState.paidByMemberId', 'nextFinancialState.paidByMemberId']
        .map(field => db.collection('financialOperations').where(field, '==', uid).limit(1)),
      ...['resultTransaction.createdByUserId', 'resultTransaction.paidByMemberId', 'resultTransaction.financialAmendedByUserId']
        .map(field => db.collection('financialCommands').where(field, '==', uid).limit(1))] : []),
  ];
  const collect = async tx => (await Promise.all(categories.map(category =>
    tx.get(category.collection.where('scopeId', '==', `user:${uid}`).limit(MAX_TASKS + 1)))))
    .flatMap((snapshot, i) => snapshot.docs.map(doc => ({category: categories[i], doc})));
  // A referenced document blocks deletion unless it is planned too or gone.
  const keptRef = async (tx, collection, refId, plannedIds) =>
    id(refId) && !plannedIds.has(refId) && (await tx.get(collection.doc(refId))).exists;
  const unplannedIn = (snapshot, plannedIds) => snapshot.docs.some(doc => !plannedIds.has(doc.id));
  const hasDependency = async (tx, entry, planned = {}) => {
    const plannedTaskIds = planned.task ?? new Set();
    const refs = entry.data ?? entry;
    if (entry.kind === 'taskEvent') {
      // Solo history may only outlive its task inside this reset: the task
      // must be planned for deletion too, or already gone.
      const taskId = refs.taskId;
      if (!id(taskId) || plannedTaskIds.has(taskId)) return false;
      return (await tx.get(tasks.doc(taskId))).exists;
    }
    if (manual && entry.kind === 'purchaseEvent') {
      // Deleting a reversal while its purchase stays would revive that
      // purchase in history; the purchase must go too (or be gone).
      return await keptRef(tx, listItems, refs.itemId, planned.listItem) ||
        await keptRef(tx, lists, refs.listId, planned.list) ||
        (refs.source === 'reverted' && await keptRef(tx, purchaseEvents, refs.revertsEventId, planned.purchaseEvent));
    }
    if (manual && entry.kind === 'listItem') {
      const history = await tx.get(purchaseEvents.where('itemId', '==', entry.id).limit(MAX_TASKS + 1));
      return await keptRef(tx, lists, refs.listId, planned.list) || unplannedIn(history, planned.purchaseEvent);
    }
    if (manual && entry.kind === 'list') {
      const [linkedTasks, consumption, items, events] = await Promise.all([
        tx.get(tasks.where('listId', '==', entry.id).limit(1)),
        tx.get(db.collection('consumption_events').where('listId', '==', entry.id).limit(1)),
        tx.get(listItems.where('listId', '==', entry.id).limit(MAX_TASKS + 1)),
        tx.get(purchaseEvents.where('listId', '==', entry.id).limit(MAX_TASKS + 1)),
      ]);
      return !linkedTasks.empty || !consumption.empty ||
        unplannedIn(items, planned.listItem) || unplannedIn(events, planned.purchaseEvent);
    }
    if (history && entry.kind === 'task') {
      const [chained, events] = await Promise.all([
        tx.get(tasks.where('previousTaskId', '==', entry.id).limit(1)),
        tx.get(taskEvents.where('taskId', '==', entry.id).limit(MAX_TASKS + 1)),
      ]);
      // History of this task written in any other scope is not the caller's.
      return !chained.empty || events.docs.some(doc => doc.data().scopeId !== `user:${uid}`);
    }
    const queries = entry.kind === 'list'
      ? [tasks, ...['household_list_items', 'household_list_purchase_events', 'consumption_events']
        .map(name => db.collection(name))].map(collection => collection.where('listId', '==', entry.id).limit(1))
      : [tasks.where(entry.kind === 'routine' ? 'routineId' : 'previousTaskId', '==', entry.id).limit(1)];
    return (await Promise.all(queries.map(query => tx.get(query)))).some(snapshot => !snapshot.empty);
  };
  const view = state => ({commandId, version, status: state.status, cursor: state.cursor, planned: state.plan?.length ?? 0,
    ...(state.reason ? {reason: state.reason} : {})});
  return db.runTransaction(async tx => {
    const [lockDoc, commandDoc] = await Promise.all([tx.get(marker), tx.get(command)]);
    const lock = lockDoc.data();
    const state = commandDoc.data();
    if (state && (state.uid !== uid || state.version !== version)) throw new Error('personal_reset_command_conflict');
    if (state && ['completed', 'rejected'].includes(state.status)) return view(state);
    if (!state) {
      if (lock && lock.status !== 'completed') throw new Error('personal_reset_other_command_active');
      const next = {uid, commandId, version, status: 'preflight', cursor: 0};
      tx.set(marker, {commandId, version, status: 'running'});
      tx.create(command, next);
      return view(next);
    }
    if (lock?.commandId !== commandId || lock.version !== version || lock.status !== 'running') throw new Error('personal_reset_marker_conflict');
    if (state.status === 'preflight') {
      // This pilot has no certified classifier for financial or other Solo
      // data. Observing any such footprint refuses the whole command.
      const [eligible, ...outside] = await Promise.all([collect(tx), ...unsupported.map(query => tx.get(query))]);
      const reject = reason => {
        const next = {...state, status: 'rejected', reason};
        tx.update(command, {status: next.status, reason});
        // The barrier is released, but the command itself remains rejected.
        tx.update(marker, {status: 'completed', outcome: 'rejected'});
        return view(next);
      };
      if (outside.some(snapshot => !snapshot.empty)) return reject('unsupported_or_inconclusive_scope');
      // v5: any financial link in the caller's Solo lists, items or purchase
      // history keeps that data out of a personal reset: refuse everything.
      if (manual && eligible.some(({doc, category}) => ['list', 'listItem', 'purchaseEvent'].includes(category.kind) &&
          financiallyLinked(doc.data()))) {
        return reject('solo_financial_link_found');
      }
      if (eligible.length > MAX_TASKS || eligible.some(({doc, category}) => !id(doc.id) || !category.eligible(doc.data(), uid, doc.id))) {
        return reject(multi ? 'solo_independence_unverified' : 'task_independence_unverified');
      }
      const planned = plannedIds(eligible.map(({doc, category}) => ({id: doc.id, kind: category.kind})));
      for (const {doc, category} of eligible) {
        if (await hasDependency(tx, {id: doc.id, kind: category.kind, data: doc.data()}, planned)) {
          return reject(multi ? 'solo_dependency_found' : 'task_dependency_found');
        }
      }
      const plan = eligible.map(({doc, category}) => ({id: doc.id, digest: fingerprint(doc.data()),
        ...(multi ? {kind: category.kind} : {}),
        ...planRefs(category.kind, doc.data())}));
      tx.update(command, {plan, status: 'planned'});
      return view({...state, plan, status: 'planned'});
    }
    if (state.status !== 'planned' || !Array.isArray(state.plan) || !Number.isInteger(state.cursor) ||
        state.cursor < 0 || state.cursor > state.plan.length || state.plan.some(entry => !id(entry.id) ||
          (multi ? !categories.some(category => category.kind === entry.kind) : entry.kind !== undefined))) throw new Error('personal_reset_plan_invalid');
    const remaining = state.plan.slice(state.cursor);
    const [current, ...outside] = await Promise.all([collect(tx), ...(multi ? unsupported.map(query => tx.get(query)) : [])]);
    if (outside.some(snapshot => !snapshot.empty)) throw new Error('personal_reset_scope_expanded');
    const expected = new Map(remaining.map(entry => [`${entry.kind ?? 'task'}/${entry.id}`, entry.digest]));
    if (current.length !== expected.size || current.some(({doc, category}) => !category.eligible(doc.data(), uid, doc.id) ||
        fingerprint(doc.data()) !== expected.get(`${category.kind}/${doc.id}`))) throw new Error('personal_reset_scope_changed');
    const planned = plannedIds(state.plan);
    for (const entry of multi ? state.plan : remaining.slice(0, BATCH_SIZE)) {
      if (await hasDependency(tx, entry, planned)) throw new Error('personal_reset_dependency_changed');
    }
    if (!remaining.length) {
      tx.update(command, {status: 'completed'});
      tx.update(marker, {status: 'completed', outcome: 'applied'});
      return view({...state, status: 'completed'});
    }
    const batch = remaining.slice(0, BATCH_SIZE);
    for (const entry of batch) tx.delete(categories.find(category => category.kind === (entry.kind ?? 'task')).collection.doc(entry.id));
    const cursor = state.cursor + batch.length;
    tx.update(command, {cursor});
    return view({...state, cursor});
  });
}

module.exports = {isIsolatedResetEmulator, stepPersonalReset};
