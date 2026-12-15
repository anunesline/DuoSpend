'use strict';

const {fingerprint} = require('./financial-ledger');

const VERSION = 'solo-standalone-tasks-v1';
const MULTI_VERSION = 'solo-tasks-routines-v2';
const LIST_VERSION = 'solo-tasks-routines-empty-lists-v3';
const MAX_TASKS = 40;
const BATCH_SIZE = 2;
const taskFields = new Set(`id scopeId scope title notes assigneeId status dueAt repeatEveryDays createdAt updatedAt
  completedAt completedByUserId listId taskCategory reminderMinutesBefore lastRemindedAt lastRemindedByUserId
  markedOverdueAt routineId routineStepIndex previousTaskId`.split(/\s+/));
const routineFields = new Set('id scopeId name steps repeatEveryDays createdAt updatedAt'.split(' '));
const stepFields = new Set(['title', 'notes', 'delayMinutes', 'assigneeId']);
const listFields = new Set('id scopeId name type status createdAt updatedAt financialReferenceId'.split(' '));
const id = value => typeof value === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(value);
const textOrNull = value => value == null || typeof value === 'string';

function isIsolatedResetEmulator(env = process.env) {
  return env.FUNCTIONS_EMULATOR === 'true' && env.GCLOUD_PROJECT === 'demo-orbit-security' &&
    /^127\.0\.0\.1:\d+$/.test(env.FIRESTORE_EMULATOR_HOST || '') &&
    /^127\.0\.0\.1:\d+$/.test(env.FIREBASE_AUTH_EMULATOR_HOST || '');
}

function standalone(task, uid, docId) {
  return task?.id === docId && task.scope === 'personal' && task.scopeId === `user:${uid}` &&
    Object.keys(task).every(key => taskFields.has(key)) &&
    ['listId', 'routineId', 'routineStepIndex', 'previousTaskId', 'repeatEveryDays', 'reminderMinutesBefore',
      'lastRemindedAt', 'lastRemindedByUserId'].every(key => task[key] == null) &&
    [task.assigneeId, task.completedByUserId].every(value => value == null || value === uid);
}

function standaloneRoutine(routine, uid, docId) {
  return routine?.id === docId && routine.scopeId === `user:${uid}` && routine.repeatEveryDays == null &&
    Object.keys(routine).every(key => routineFields.has(key)) &&
    typeof routine.name === 'string' && !!routine.name.trim() &&
    ['createdAt', 'updatedAt'].every(key => textOrNull(routine[key])) &&
    Array.isArray(routine.steps) && routine.steps.length > 0 && routine.steps.length <= 40 && routine.steps.every(step =>
      step && Object.keys(step).every(key => stepFields.has(key)) && typeof step.title === 'string' && !!step.title.trim() &&
      textOrNull(step.notes) && (step.assigneeId == null || step.assigneeId === uid) &&
      Number.isInteger(step.delayMinutes) && step.delayMinutes >= 0);
}

function standaloneV2Task(task, uid, docId) {
  return standalone(task, uid, docId) && typeof task.title === 'string' && !!task.title.trim() &&
    ['notes', 'status', 'dueAt', 'createdAt', 'updatedAt', 'completedAt', 'taskCategory', 'markedOverdueAt']
      .every(key => textOrNull(task[key]));
}

function standaloneList(list, uid, docId) {
  return list?.id === docId && list.scopeId === `user:${uid}` && list.type === 'general' &&
    ['active', 'archived'].includes(list.status) && list.financialReferenceId == null &&
    typeof list.name === 'string' && !!list.name.trim() && Object.keys(list).every(key => listFields.has(key)) &&
    ['createdAt', 'updatedAt'].every(key => textOrNull(list[key]));
}

async function stepPersonalReset(db, uid, input) {
  if (!isIsolatedResetEmulator()) throw new Error('personal_reset_demo_only');
  const {commandId, version} = input || {};
  if (!id(uid) || !id(commandId) || ![VERSION, MULTI_VERSION, LIST_VERSION].includes(version) || Object.keys(input).some(key => !['commandId', 'version'].includes(key))) {
    throw new Error('personal_reset_command_invalid');
  }
  const marker = db.doc(`personalFinancialResets/${uid}`);
  const command = marker.collection('commands').doc(commandId);
  const tasks = db.collection('household_tasks');
  const routines = db.collection('household_routines');
  const lists = db.collection('household_lists');
  const includeLists = version === LIST_VERSION;
  const multi = version !== VERSION;
  const categories = [{kind: 'task', collection: tasks, eligible: multi ? standaloneV2Task : standalone},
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
    ...['consumption_events', ...(!includeLists ? ['household_lists'] : []), 'household_list_items', 'household_list_purchase_events', ...(!multi ? ['household_routines'] : [])]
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
  const hasDependency = async (tx, entry) => {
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
      if (eligible.length > MAX_TASKS || eligible.some(({doc, category}) => !id(doc.id) || !category.eligible(doc.data(), uid, doc.id))) {
        return reject(multi ? 'solo_independence_unverified' : 'task_independence_unverified');
      }
      for (const {doc, category} of eligible) {
        if (await hasDependency(tx, {id: doc.id, kind: category.kind})) return reject(multi ? 'solo_dependency_found' : 'task_dependency_found');
      }
      const plan = eligible.map(({doc, category}) => ({id: doc.id, digest: fingerprint(doc.data()), ...(multi ? {kind: category.kind} : {})}));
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
    for (const entry of multi ? state.plan : remaining.slice(0, BATCH_SIZE)) {
      if (await hasDependency(tx, entry)) throw new Error('personal_reset_dependency_changed');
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
