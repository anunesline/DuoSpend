'use strict';

const {assertOwnerFinancialWritesOpen} = require('./card-lifecycle');
const {fingerprint, amountToCents} = require('./financial-ledger');
const validId = v => typeof v === 'string' && v.length > 0 && v.length <= 200 && !v.includes('/') && v !== '.' && v !== '..';
const stamp = v => typeof v === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}$/.test(v) &&
  Number.isFinite(Date.parse(`${v}Z`)) && new Date(`${v}Z`).toISOString() === `${v}Z`;
const day = v => v.slice(0, 10);

function advance(iso, frequency) {
  const date = new Date(`${iso}Z`);
  if (frequency === 'daily' || frequency === 'weekly') date.setUTCDate(date.getUTCDate() + (frequency === 'daily' ? 1 : 7));
  else {
    const n = date.getUTCDate();
    date.setUTCDate(1);
    date.setUTCMonth(date.getUTCMonth() + (frequency === 'monthly' ? 1 : 12));
    const limit = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + 1, 0)).getUTCDate();
    date.setUTCDate(Math.min(n, limit));
  }
  return date.toISOString().slice(0, -1);
}

async function editRecurringOccurrence(db, uid, input) {
  const {walletId, shared, transactionId, occurrenceDay, scope, patch} = input || {};
  if (![uid, walletId, transactionId].every(validId) || typeof shared !== 'boolean' ||
      !stamp(`${occurrenceDay}T00:00:00.000`) || !['onlyThis', 'thisAndFollowing'].includes(scope) ||
      !patch || Array.isArray(patch) || typeof patch !== 'object' ||
      Object.keys(patch).some(key => !['date', 'description', 'value', 'category', 'subcategory', 'notes'].includes(key)) ||
      !stamp(patch.date) || ![patch.description, patch.category, patch.subcategory].every(v => typeof v === 'string' && v.length <= 4096) ||
      !patch.description.trim() || (patch.notes !== null && (typeof patch.notes !== 'string' || patch.notes.length > 4096)) ||
      typeof patch.value !== 'number' || amountToCents(patch.value, 'recurring_value') <= 0) throw new Error('recurring_edit_invalid');
  const user = db.collection('users').doc(uid);
  const principal = walletId === 'principal' && !shared;
  const wallet = principal ? user.collection('wallets').doc(walletId) : db.collection('wallets').doc(walletId);
  const rows = (shared ? wallet : user).collection('transactions');
  const template = rows.doc(transactionId);
  const key = fingerprint([template.path, occurrenceDay]);
  const journal = db.collection('financialOperations').doc(`recurring-edit:${key}`);
  const signature = fingerprint([uid, scope, patch]);
  return db.runTransaction(async tx => {
    const [account, original, replay] = await tx.getAll(wallet, template, journal);
    const w = account.data();
    const members = shared && Array.isArray(w?.memberIds) ? w.memberIds : [uid];
    if (!w || (shared ? w.type !== 'shared' || !members.includes(uid) || !members.includes(w.ownerId) :
      (w.type ?? (principal ? 'individual' : null)) !== 'individual' || (w.ownerId ?? (principal ? uid : null)) !== uid)) {
      throw new Error('transaction_maintenance_access_denied');
    }
    await Promise.all([...new Set(members)].map(member => assertOwnerFinancialWritesOpen(db, tx, member)));
    if (replay.exists) {
      if (replay.data().signature !== signature) throw new Error('transaction_maintenance_conflict');
      return {transaction: replay.data().transaction};
    }
    const row = original.data();
    const start = row?.recurringStartDate ?? row?.date;
    if (!row || row.id !== transactionId || row.walletId !== walletId || !row.isRecurring || !validId(row.recurringId) ||
      !['daily', 'weekly', 'monthly', 'yearly'].includes(row.recurringFrequency) || !stamp(start) ||
      (!row.recurringNeverEnds && !stamp(row.recurringEndDate)) ||
      row.financialStatus !== 'pending' || row.isSettlement || row.settlementId || row.isInstallment || row.installmentGroupId ||
      row.financialSettledAt || row.financialReversedAt || row.financialAmendedAt || row.cardUsedByMemberId ||
      (row.financialRevision ?? 0) !== 0 || (row.financialLedgerVersion ?? 0) !== 0 ||
      (row.paymentMethod != null && !['cash', 'pix', 'debitCard', 'boleto', 'carne', 'other'].includes(row.paymentMethod)) ||
      (Object.keys(row.memberShares || {}).length && row.value !== patch.value)) {
      throw new Error('transaction_maintenance_protected_history');
    }
    const dependencies = [db.collection('financialOperations').where('transactionId', '==', transactionId),
      db.collection('financialOperations').where('transactionPath', '==', template.path),
      db.collection('purchaseFinancialBindings').where('transactionPath', '==', template.path),
      db.collection('household_list_items').where('financialReferenceId', '==', transactionId),
      db.collection('household_lists').where('financialReferenceId', '==', transactionId)];
    if ((await Promise.all(dependencies.map(query => tx.get(query.limit(1))))).some(result => !result.empty)) {
      throw new Error('transaction_maintenance_protected_history');
    }
    let current = start, previous = null;
    for (let i = 0; day(current) < occurrenceDay && i < 10000; i++) {
      previous = current;
      current = advance(current, row.recurringFrequency);
    }
    if (day(current) !== occurrenceDay || (!row.recurringNeverEnds && day(current) > day(row.recurringEndDate))) throw new Error('recurring_edit_invalid');
    const occurrence = rows.doc(`${transactionId}-${current}`);
    if ((await tx.get(occurrence)).exists) throw new Error('transaction_maintenance_protected_history');
    let future = advance(current, row.recurringFrequency);
    for (let i = 0; row.recurringNeverEnds || day(future) <= day(row.recurringEndDate); i++) {
      if (i === 100) throw new Error('recurring_edit_invalid');
      const existing = await tx.get(rows.doc(`${transactionId}-${future}`));
      if (!existing.exists) break;
      if (existing.data().isRecurring || existing.data().recurringId !== row.recurringId) throw new Error('transaction_maintenance_conflict');
      future = advance(future, row.recurringFrequency);
    }
    const futureRef = rows.doc(`recurring-${key}`);
    if ((await tx.get(futureRef)).exists) throw new Error('transaction_maintenance_conflict');
    const edited = {...row, ...patch, id: occurrence.id, isRecurring: false};
    if (previous === null) tx.delete(template);
    else tx.update(template, {recurringEndDate: previous, recurringNeverEnds: false});
    tx.create(occurrence, edited);
    if (row.recurringNeverEnds || day(future) <= day(row.recurringEndDate)) {
      tx.create(futureRef, {...(scope === 'thisAndFollowing' ? edited : row), id: futureRef.id,
        date: future, recurringStartDate: future, isRecurring: true});
    }
    tx.create(journal, {operationType: 'recurringOccurrenceEdit', actorUserId: uid, signature, transaction: edited,
      transactionPath: occurrence.path, sourceTemplatePath: template.path, state: 'applied', createdAt: new Date().toISOString()});
    return {transaction: edited};
  });
}

module.exports = {editRecurringOccurrence};
