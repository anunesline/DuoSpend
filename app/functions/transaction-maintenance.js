'use strict';

const {assertOwnerFinancialWritesOpen} = require('./card-lifecycle');
const {fingerprint} = require('./financial-ledger');
const {stageSettlementSource} = require('./settlement-source');

const id = value => typeof value === 'string' && /^[^/]{1,256}$/.test(value) &&
  value === value.trim() && value !== '.' && value !== '..';
const metadata = new Set(['description', 'category', 'subcategory', 'notes']);
const dates = new Set(['date', 'dueDate', 'recurringStartDate', 'recurringEndDate']);
const schedule = new Set(['recurringFrequency', 'recurringStartDate', 'recurringEndDate', 'recurringNeverEnds']);
const frequencies = new Set(['daily', 'weekly', 'monthly', 'yearly']);

async function updateTransactionDetails(db, uid, input) {
  const {transactionId, walletId, shared = false, patch} = input || {};
  if (!id(uid) || !id(transactionId) || !id(walletId) || typeof shared !== 'boolean' ||
      !patch || typeof patch !== 'object' || Array.isArray(patch) || !Object.keys(patch).length) {
    throw new Error('transaction_maintenance_input_invalid');
  }
  for (const [key, value] of Object.entries(patch)) {
    const valid = metadata.has(key) ? (key === 'notes' && value === null) ||
      (typeof value === 'string' && value.length <= 4096 && (key !== 'description' || value.trim())) :
      dates.has(key) ? (key !== 'date' && key !== 'recurringStartDate' && value === null) ||
        (typeof value === 'string' && Number.isFinite(Date.parse(value))) :
      key === 'value' ? typeof value === 'number' && Number.isFinite(value) && value > 0 :
      key === 'confirmationStatus' ? ['accepted', 'rejected'].includes(value) :
      key === 'purchaseFor' ? ['self', 'partner', 'both'].includes(value) :
      key === 'plannedPayerMemberId' ? id(value) :
      key === 'recurringNeverEnds' ? typeof value === 'boolean' :
      key === 'recurringFrequency' && frequencies.has(value);
    if (!valid) throw new Error('transaction_maintenance_field_invalid');
  }

  const user = db.collection('users').doc(uid);
  const wallet = !shared && walletId === 'principal'
    ? user.collection('wallets').doc('principal') : db.collection('wallets').doc(walletId);
  const ref = (shared ? wallet : user).collection('transactions').doc(transactionId);
  return db.runTransaction(async tx => {
    const [walletDoc, stored] = await tx.getAll(wallet, ref);
    const account = walletDoc.data();
    const original = stored.data();
    const members = shared && Array.isArray(account?.memberIds) ? [...new Set(account.memberIds)] : [uid];
    const privatePrincipal = !shared && walletId === 'principal';
    if (!account || !original || original.walletId !== walletId || original.id !== transactionId ||
        (shared ? account.type !== 'shared' || !members.includes(uid) || !members.includes(account.ownerId) :
          (account.type ?? (privatePrincipal ? 'individual' : null)) !== 'individual' ||
          (account.ownerId ?? (privatePrincipal ? uid : null)) !== uid)) {
      throw new Error('transaction_maintenance_access_denied');
    }
    await Promise.all(members.map(member => assertOwnerFinancialWritesOpen(db, tx, member)));
    if (Object.hasOwn(patch, 'purchaseFor') || Object.hasOwn(patch, 'plannedPayerMemberId')) {
      if (Object.keys(patch).length !== 1 || original.isSettlement || original.settlementId ||
          (!shared && original.financialStatus === 'settled' && original.paidByMemberId && original.paidByMemberId !== uid)) {
        throw new Error('transaction_maintenance_protected_history');
      }
      let change;
      if (Object.hasOwn(patch, 'purchaseFor')) {
        if (!shared && patch.purchaseFor !== 'self') throw new Error('transaction_maintenance_access_denied');
        change = {purchaseFor: patch.purchaseFor};
      } else {
        if (!shared || !members.includes(patch.plannedPayerMemberId)) throw new Error('transaction_maintenance_access_denied');
        if (original.financialStatus !== 'pending' || original.financialSettledAt || original.financialReversedAt ||
            (original.financialRevision ?? 0) !== 0 || (original.financialLedgerVersion ?? 0) !== 0) {
          throw new Error('transaction_maintenance_protected_history');
        }
        const impact = await tx.get(db.collection('financialOperations').doc(`${transactionId}:wallet-impact:v1`));
        if (impact.exists) throw new Error('transaction_maintenance_protected_history');
        change = {plannedPayerMemberId: patch.plannedPayerMemberId, paidByMemberId: null};
      }
      if (Object.entries(change).some(([key, value]) => original[key] !== value)) tx.update(ref, change);
      return {transaction: {...original, ...change}};
    }
    if (Object.hasOwn(patch, 'confirmationStatus')) {
      if (Object.keys(patch).length !== 1 || !shared || original.type !== 'expense' || original.isSettlement ||
          !original.splitType || original.splitType === 'none' ||
          !Object.keys(original.memberShares || {}).length || !members.includes(original.paidByMemberId) ||
          original.paidByMemberId === uid || original.purchaseFor !== 'both') {
        throw new Error('transaction_confirmation_access_denied');
      }
      if (original.confirmationStatus === patch.confirmationStatus) return {transaction: original};
      if (original.confirmationStatus !== 'pending') throw new Error('transaction_confirmation_already_resolved');
      const decision = {confirmationStatus: patch.confirmationStatus, confirmationRespondedByMemberId: uid,
        confirmationResolvedAt: new Date().toISOString()};
      tx.update(ref, decision);
      const reconciliationId = patch.confirmationStatus === 'accepted'
        ? await stageSettlementSource(db, tx, {walletRef: wallet, wallet: account,
          transactionRefs: [ref], kind: 'shared-acceptance', sourceId: transactionId,
          uid, now: decision.confirmationResolvedAt}) : null;
      return {transaction: {...original, ...decision},
        reconciliationStatus: reconciliationId ? 'pending' : 'notRequired', reconciliationId};
    }
    const changes = Object.fromEntries(Object.entries(patch).filter(([key, value]) => original[key] !== value));
    const pending = original.financialStatus === 'pending' && !original.financialSettledAt &&
      !original.financialReversedAt && !original.isSettlement && !original.settlementId &&
      !['creditCard', 'balanceCard', 'prepaidCard'].includes(original.paymentMethod) && !original.cardUsedByMemberId;
    if (original.isSettlement || original.settlementId ||
        Object.keys(changes).some(key => (key === 'date' || key === 'dueDate' || key === 'value') && !pending) ||
        (changes.value !== undefined && (original.isInstallment || original.responsibilityStatus ||
          Object.keys(original.memberShares || {}).length > 0)) ||
        (Object.keys(changes).some(key => schedule.has(key)) && (!pending || !original.isRecurring || !id(original.recurringId)))) {
      throw new Error('transaction_maintenance_protected_history');
    }
    if (Object.keys(changes).some(key => schedule.has(key))) {
      const next = {...original, ...changes};
      const start = Date.parse(next.recurringStartDate);
      const end = Date.parse(next.recurringEndDate);
      if (!frequencies.has(next.recurringFrequency) || !Number.isFinite(start) ||
          (next.recurringNeverEnds ? next.recurringEndDate != null : !Number.isFinite(end) || end < start)) {
        throw new Error('transaction_maintenance_schedule_invalid');
      }
    }
    if (Object.keys(changes).some(key => !metadata.has(key))) {
      const ledger = db.collection('financialOperations');
      const evidence = await tx.getAll(...['wallet-impact:v1', 'wallet-reversal:v1', 'financial-amendment:1']
        .map(suffix => ledger.doc(`${transactionId}:${suffix}`)));
      if (evidence.some(snapshot => snapshot.exists)) throw new Error('transaction_maintenance_protected_history');
    }
    if (Object.keys(changes).length) tx.update(ref, changes);
    return {transaction: {...original, ...changes}};
  });
}

async function deletePendingTransactions(db, uid, input) {
  const {walletId, shared = false, transactionId, recurringId} = input || {};
  if (!id(uid) || !id(walletId) || typeof shared !== 'boolean' ||
      !((id(transactionId) && recurringId === undefined) || (id(recurringId) && transactionId === undefined))) {
    throw new Error('transaction_maintenance_input_invalid');
  }
  const user = db.collection('users').doc(uid);
  const principal = !shared && walletId === 'principal';
  const wallet = principal ? user.collection('wallets').doc(walletId) : db.collection('wallets').doc(walletId);
  const collection = (shared ? wallet : user).collection('transactions');
  return db.runTransaction(async tx => {
    const data = (await tx.get(wallet)).data();
    const members = shared && Array.isArray(data?.memberIds) ? [...new Set(data.memberIds)] : [uid];
    if (!data || (shared ? data.type !== 'shared' || !members.includes(uid) || !members.includes(data.ownerId) :
      (data.type ?? (principal ? 'individual' : null)) !== 'individual' ||
      (data.ownerId ?? (principal ? uid : null)) !== uid)) throw new Error('transaction_maintenance_access_denied');
    await Promise.all(members.map(member => assertOwnerFinancialWritesOpen(db, tx, member)));
    const rows = transactionId ? [(await tx.get(collection.doc(transactionId)))].filter(row => row.exists) :
      (await tx.get(collection.where('recurringId', '==', recurringId).limit(101))).docs;
    if (rows.length > 100) throw new Error('transaction_maintenance_series_too_large');
    for (const row of rows) {
      const value = row.data();
      if (value.id !== row.id || value.walletId !== walletId || (recurringId && !value.isRecurring) ||
          value.financialStatus !== 'pending' || value.financialSettledAt || value.financialReversedAt ||
          value.financialAmendedAt || (value.financialRevision ?? 0) !== 0 || (value.financialLedgerVersion ?? 0) !== 0 ||
          value.isSettlement || value.settlementId || value.isInstallment || value.installmentGroupId ||
          value.cardUsedByMemberId || value.responsibilityStatus || Object.keys(value.memberShares || {}).length ||
          (value.paymentMethod != null && !['cash', 'pix', 'debitCard', 'boleto', 'carne', 'other'].includes(value.paymentMethod))) {
        throw new Error('transaction_maintenance_protected_history');
      }
      const checks = [
        db.collection('financialOperations').where('transactionId', '==', row.id),
        db.collection('financialOperations').where('transactionPath', '==', row.ref.path),
        db.collection('purchaseFinancialBindings').where('transactionPath', '==', row.ref.path),
        (shared ? wallet : user).collection('purchases').where('transactionId', '==', row.id),
        db.collection('household_list_items').where('financialReferenceId', '==', row.id),
        db.collection('household_lists').where('financialReferenceId', '==', row.id),
      ];
      if ((await Promise.all(checks.map(query => tx.get(query.limit(1))))).some(snapshot => !snapshot.empty)) {
        throw new Error('transaction_maintenance_protected_history');
      }
    }
    for (const row of rows) tx.delete(row.ref);
    return {deleted: rows.length};
  });
}

async function assignPendingTransaction(db, uid, input) {
  const {walletId, shared = false, transactionId, payerId, sourceId,
    expectedPayer = null, expectedSource = null, expectedValue} = input || {};
  if (![uid, walletId, transactionId, payerId, sourceId].every(id) || typeof shared !== 'boolean' ||
      ![expectedPayer, expectedSource].every(value => value === null || id(value)) ||
      !Number.isFinite(expectedValue) || expectedValue <= 0) throw new Error('transaction_maintenance_input_invalid');
  const users = db.collection('users');
  const wallets = db.collection('wallets');
  const walletRef = key => key === 'principal' ? users.doc(uid).collection('wallets').doc(key) : wallets.doc(key);
  const accountRef = walletRef(walletId);
  const sourceRef = walletRef(sourceId);
  const ref = (shared ? accountRef : users.doc(uid)).collection('transactions').doc(transactionId);
  const authorized = (wallet, key, member) => wallet && ((wallet.type ?? (key === 'principal' ? 'individual' : null)) === 'individual'
    ? (wallet.ownerId ?? (key === 'principal' ? uid : null)) === uid && member === uid
    : wallet.type === 'shared' && Array.isArray(wallet.memberIds) && wallet.memberIds.includes(wallet.ownerId) &&
      wallet.memberIds.includes(uid) && wallet.memberIds.includes(member));
  return db.runTransaction(async tx => {
    const [accountDoc, sourceDoc, record] = await Promise.all([tx.get(accountRef), tx.get(sourceRef), tx.get(ref)]);
    const account = accountDoc.data();
    const source = sourceDoc.data();
    const previous = record.data();
    if (!authorized(account, walletId, payerId) || !authorized(source, sourceId, payerId) ||
        (account.type === 'shared') !== shared || previous?.id !== transactionId || previous.walletId !== walletId) {
      throw new Error('transaction_maintenance_access_denied');
    }
    const members = new Set([uid, payerId, ...(shared ? account.memberIds : []), ...(source.type === 'shared' ? source.memberIds : [])]);
    if (id(previous.paidByMemberId)) members.add(previous.paidByMemberId);
    await Promise.all([...members].map(member => assertOwnerFinancialWritesOpen(db, tx, member)));
    if (previous.financialStatus !== 'pending' || previous.financialSettledAt || previous.financialReversedAt ||
        previous.financialAmendedAt || previous.isSettlement || previous.settlementId || previous.cardUsedByMemberId ||
        (previous.financialRevision ?? 0) !== 0 || (previous.financialLedgerVersion ?? 0) !== 0 ||
        (previous.paymentMethod != null && !['cash', 'pix', 'debitCard', 'boleto', 'carne', 'other'].includes(previous.paymentMethod))) {
      throw new Error('transaction_maintenance_protected_history');
    }
    if (previous.value !== expectedValue) throw new Error('transaction_maintenance_conflict');
    if (previous.paidByMemberId === payerId && previous.paymentSourceId === sourceId) return {transaction: previous};
    if ((previous.paidByMemberId ?? null) !== expectedPayer || (previous.paymentSourceId ?? null) !== expectedSource) {
      throw new Error('transaction_maintenance_conflict');
    }
    const ledger = db.collection('financialOperations');
    const journal = ledger.doc(`pending-assignment:${fingerprint([ref.path, uid, expectedPayer, expectedSource, payerId, sourceId])}`);
    const [impact, existing] = await tx.getAll(ledger.doc(`${transactionId}:wallet-impact:v1`), journal);
    if (impact.exists) throw new Error('transaction_maintenance_protected_history');
    if (existing.exists) throw new Error('transaction_maintenance_conflict');
    const change = {paidByMemberId: payerId, paymentSourceId: sourceId};
    tx.update(ref, change);
    tx.create(journal, {operationType: 'financialAssignmentMigration', transactionId, transactionPath: ref.path,
      sourceWalletId: expectedSource, destinationWalletId: sourceId, previousPayerMemberId: expectedPayer,
      payerMemberId: payerId, actorUserId: uid, state: 'applied', createdAt: new Date().toISOString()});
    return {transaction: {...previous, ...change}};
  });
}

async function migratePendingTransaction(db, uid, input) {
  const {transactionId, from, to, fromShared, toShared} = input || {};
  if (![uid, transactionId, from, to].every(id) || from === to ||
      typeof fromShared !== 'boolean' || typeof toShared !== 'boolean') throw new Error('transaction_maintenance_input_invalid');
  const user = db.collection('users').doc(uid);
  const wallet = (key, shared) => key === 'principal' && !shared ? user.collection('wallets').doc(key) : db.collection('wallets').doc(key);
  const origin = wallet(from, fromShared), destination = wallet(to, toShared);
  const old = (fromShared ? origin : user).collection('transactions').doc(transactionId);
  const next = (toShared ? destination : user).collection('transactions').doc(transactionId);
  const journal = db.collection('financialOperations').doc(`pending-wallet-move:${fingerprint([old.path, from, next.path, to, uid])}`);
  return db.runTransaction(async tx => {
    const [a, b, stored, target, event] = await Promise.all([tx.get(origin), tx.get(destination), tx.get(old), tx.get(next), tx.get(journal)]);
    const members = (snapshot, key, shared) => {
      const value = snapshot.data();
      const principal = key === 'principal' && !shared;
      if (value && shared && value.type === 'shared' && Array.isArray(value.memberIds) &&
          value.memberIds.includes(uid) && value.memberIds.includes(value.ownerId)) return value.memberIds;
      if (value && !shared && (value.type ?? (principal ? 'individual' : null)) === 'individual' &&
          (value.ownerId ?? (principal ? uid : null)) === uid) return [uid];
      throw new Error('transaction_maintenance_access_denied');
    };
    const targetMembers = members(b, to, toShared);
    await Promise.all([...new Set([...members(a, from, fromShared), ...targetMembers])]
      .map(member => assertOwnerFinancialWritesOpen(db, tx, member)));
    const value = stored.data();
    if (event.exists) {
      if (target.data()?.walletId === to && target.data()?.id === transactionId && (old.path === next.path || !stored.exists)) {
        return {transaction: target.data()};
      }
      throw new Error('transaction_maintenance_conflict');
    }
    if (!value || value.walletId !== from || value.id !== transactionId || (old.path !== next.path && target.exists)) {
      throw new Error('transaction_maintenance_conflict');
    }
    if (value.financialStatus !== 'pending' || value.financialSettledAt || value.financialReversedAt ||
        value.financialAmendedAt || value.isSettlement || value.settlementId || value.cardUsedByMemberId || value.isRecurring ||
        value.recurringId || value.isInstallment || value.installmentGroupId ||
        (value.financialRevision ?? 0) !== 0 || (value.financialLedgerVersion ?? 0) !== 0 ||
        (value.paymentMethod != null && !['cash', 'pix', 'debitCard', 'boleto', 'carne', 'other'].includes(value.paymentMethod)) ||
        [value.createdByUserId, value.plannedPayerMemberId, value.paidByMemberId, ...Object.keys(value.memberShares || {})]
          .some(member => member != null && !targetMembers.includes(member)) ||
        (!toShared && ['partner', 'both'].includes(value.purchaseFor))) throw new Error('transaction_maintenance_protected_history');
    const ledger = db.collection('financialOperations');
    const history = await tx.get(ledger.where('transactionId', '==', transactionId).limit(101));
    if (history.size > 100 || history.docs.some(item => {
      const prior = item.data();
      return prior.operationType !== 'transactionWalletMigration' || prior.state !== 'applied' ||
        prior.actorUserId !== uid || !item.id.startsWith('pending-wallet-move:');
    })) throw new Error('transaction_maintenance_protected_history');
    const checks = [ledger.where('transactionPath', '==', old.path),
      db.collection('purchaseFinancialBindings').where('transactionPath', '==', old.path),
      db.collection('household_list_items').where('financialReferenceId', '==', transactionId)];
    if ((await Promise.all(checks.map(query => tx.get(query.limit(1))))).some(result => !result.empty)) {
      throw new Error('transaction_maintenance_protected_history');
    }
    const moved = {...value, walletId: to};
    if (old.path === next.path) tx.update(old, {walletId: to});
    else { tx.create(next, moved); tx.delete(old); }
    tx.create(journal, {operationType: 'transactionWalletMigration', transactionId, sourceWalletId: from,
      destinationWalletId: to, actorUserId: uid, state: 'applied', createdAt: new Date().toISOString()});
    return {transaction: moved};
  });
}

module.exports = {updateTransactionDetails, deletePendingTransactions, assignPendingTransaction, migratePendingTransaction};
