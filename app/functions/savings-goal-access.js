'use strict';

const {assertOwnerFinancialWritesOpen} = require('./card-lifecycle');

const validId = value => typeof value === 'string' && value.length > 0 &&
  value.length <= 256 && value.trim() === value && !value.includes('/');
const deny = reason => { throw new Error(reason); };
const categories = new Set(['travel', 'emergency', 'vehicle', 'housing',
  'education', 'health', 'shopping', 'investment', 'others']);
const goalFields = ['id', 'walletId', 'name', 'targetAmount', 'savedAmount',
  'category', 'deadline', 'createdByUserId', 'memberIds', 'status',
  'createdAt', 'updatedAt'];
const movementFields = ['id', 'goalId', 'walletId', 'type', 'amount',
  'createdByUserId', 'occurredAt'];
const project = (data, keys) => Object.fromEntries(keys
  .filter(key => Object.hasOwn(data, key)).map(key => [key, data[key]]));

function createSavingsGoalAccess(db, clock = () => new Date().toISOString()) {
  const goals = db.collection('savingsGoals');
  const walletRef = (uid, id) => id === 'principal'
    ? db.collection('users').doc(uid).collection('wallets').doc('principal')
    : db.collection('wallets').doc(id);
  async function scope(tx, uid, id) {
    if (!validId(id)) deny('goal_wallet_invalid');
    const snapshot = await tx.get(walletRef(uid, id));
    if (!snapshot.exists) deny('goal_wallet_not_found');
    const wallet = snapshot.data();
    const legacy = id === 'principal' && !wallet.ownerId && !wallet.type;
    const solo = legacy || (wallet.type === 'individual' && wallet.ownerId === uid);
    const shared = wallet.type === 'shared' && Array.isArray(wallet.memberIds) &&
      wallet.memberIds.includes(uid) && wallet.memberIds.includes(wallet.ownerId);
    if (!solo && !shared) deny('goal_access_denied');
    return {wallet, solo, members: solo ? [uid] : [...new Set(wallet.memberIds)]};
  }
  async function authorized(tx, uid, id) {
    if (!validId(id)) deny('goal_not_found');
    const ref = goals.doc(id);
    const snapshot = await tx.get(ref);
    if (!snapshot.exists) deny('goal_not_found');
    const goal = snapshot.data();
    if (goal.id != null && goal.id !== id) deny('goal_data_inconsistent');
    if (!validId(goal.createdByUserId) || !validId(goal.walletId) ||
        !Array.isArray(goal.memberIds) || !goal.memberIds.includes(uid)) deny('goal_access_denied');
    // The persisted membership list is not proof of current authorization.
    const access = await scope(tx, uid, goal.walletId);
    if (access.solo && goal.createdByUserId !== uid) deny('goal_access_denied');
    return {ref, goal, access};
  }
  const owner = (goal, uid) => {
    if (goal.createdByUserId !== uid) deny('goal_owner_required');
  };
  const open = (tx, members) => Promise.all(members.map(uid =>
    assertOwnerFinancialWritesOpen(db, tx, uid)));
  return {
    async get(uid, {goalId}) {
      return db.runTransaction(async tx => {
        const {goal, access} = await authorized(tx, uid, goalId);
        return {goal: {...project(goal, goalFields),
          memberIds: goal.memberIds.filter(id => access.members.includes(id))}};
      }, {readOnly: true});
    },
    async movements(uid, {goalId}) {
      return db.runTransaction(async tx => {
        const {ref} = await authorized(tx, uid, goalId);
        const rows = await tx.get(ref.collection('movements').orderBy('__name__'));
        return {movements: rows.docs.map(doc => ({...project(doc.data(), movementFields), id: doc.id}))};
      }, {readOnly: true});
    },
    async create(uid, {goalId, walletId, name, targetAmount, category, deadline}) {
      if (!validId(goalId) || !validId(walletId) || typeof name !== 'string' ||
          !name.trim() || !Number.isFinite(targetAmount) || targetAmount <= 0 ||
          !categories.has(category) || (deadline != null &&
            (typeof deadline !== 'string' || Number.isNaN(Date.parse(deadline))))) {
        deny('goal_input_invalid');
      }
      return db.runTransaction(async tx => {
        const ref = goals.doc(goalId);
        const existing = await tx.get(ref);
        if (existing.exists) deny('goal_already_exists');
        const access = await scope(tx, uid, walletId);
        await open(tx, access.members);
        const now = clock();
        const goal = {id: goalId, walletId, name: name.trim(), targetAmount,
          savedAmount: 0, category, deadline: deadline ?? null,
          createdByUserId: uid, memberIds: access.members, status: 'active',
          createdAt: now, updatedAt: now};
        tx.create(ref, goal);
        return {goal};
      });
    },
    async update(uid, {goalId, name, targetAmount, category, deadline}) {
      if (typeof name !== 'string' || !name.trim() ||
          !Number.isFinite(targetAmount) || targetAmount <= 0 ||
          (category != null && !categories.has(category)) ||
          (deadline != null && (typeof deadline !== 'string' || Number.isNaN(Date.parse(deadline))))) {
        deny('goal_input_invalid');
      }
      return db.runTransaction(async tx => {
        const {ref, goal, access} = await authorized(tx, uid, goalId);
        owner(goal, uid);
        if (goal.status === 'archived') deny('goal_archived');
        if (targetAmount < goal.savedAmount) deny('goal_target_below_saved');
        await open(tx, access.members);
        const next = {...goal, name: name.trim(), targetAmount,
          category: category ?? goal.category, deadline: deadline ?? null,
          status: goal.savedAmount >= targetAmount ? 'completed' : 'active', updatedAt: clock()};
        tx.update(ref, next);
        return {goal: next};
      });
    },
    async archive(uid, {goalId}) {
      return db.runTransaction(async tx => {
        const {ref, goal, access} = await authorized(tx, uid, goalId);
        owner(goal, uid);
        if (goal.status === 'archived') return {goal, idempotent: true};
        if (goal.savedAmount !== 0) deny('goal_not_empty');
        await open(tx, access.members);
        const next = {...goal, status: 'archived', updatedAt: clock()};
        tx.update(ref, next);
        return {goal: next, idempotent: false};
      });
    },
    async share(uid, {goalId, walletId}) {
      if (!validId(walletId) || walletId === 'principal') deny('goal_destination_invalid');
      return db.runTransaction(async tx => {
        const {ref, goal, access} = await authorized(tx, uid, goalId);
        owner(goal, uid);
        if (goal.walletId === walletId) {
          if (access.solo) deny('goal_destination_invalid');
          return {goal, idempotent: true};
        }
        if (!access.solo || goal.status === 'archived') deny('goal_share_source_invalid');
        const target = await scope(tx, uid, walletId);
        if (target.solo) deny('goal_destination_invalid');
        await open(tx, [...new Set([...access.members, ...target.members])]);
        const next = {...goal, walletId, memberIds: target.members, updatedAt: clock()};
        tx.update(ref, {walletId, memberIds: target.members, updatedAt: next.updatedAt});
        return {goal: next, idempotent: false};
      });
    },
    authorized,
  };
}

module.exports = {createSavingsGoalAccess};
