'use strict';

const {fingerprint} = require('./financial-ledger');
const {readWritableCard, assertOwnerFinancialWritesOpen} = require('./card-lifecycle');
const id = value => typeof value === 'string' && value.length > 0 && value.length <= 256 && value === value.trim() && !value.includes('/') && !['.', '..'].includes(value);
const metadata = new Set(['name', 'brand', 'barcode', 'financialCategory', 'financialSubcategory',
  'productCategoryId', 'productCategoryName', 'taxonomyId', 'consumptions']);

function validatePatch(changes, members, mode) {
  if (!changes || typeof changes !== 'object' || Array.isArray(changes) ||
      !Object.keys(changes).length || Object.keys(changes).some(key => !metadata.has(key) || (mode === 'consumption' && key !== 'consumptions'))) {
    throw new Error('purchase_item_patch_invalid');
  }
  for (const [key, value] of Object.entries(changes)) {
    if (key !== 'consumptions' && value !== null && (typeof value !== 'string' || value.length > 512)) throw new Error('purchase_item_patch_invalid');
  }
  if (mode === 'metadata' && (typeof changes.name !== 'string' || !changes.name.trim())) throw new Error('purchase_item_patch_invalid');
  if (!Object.hasOwn(changes, 'consumptions')) return;
  const rows = changes.consumptions;
  if (!Array.isArray(rows) || !rows.length || rows.length > members.length ||
      new Set(rows.map(row => row?.consumerId)).size !== rows.length || rows.some(row =>
        !members.includes(row?.consumerId) || !Number.isFinite(row.percentage) || row.percentage < 0 || row.percentage > 1 ||
        Object.keys(row).some(key => !['consumerId', 'percentage', 'quantity', 'source', 'confidence'].includes(key))) ||
      Math.abs(rows.reduce((sum, row) => sum + row.percentage, 0) - 1) > 0.000001) {
    throw new Error('purchase_item_consumptions_invalid');
  }
}

async function mutatePurchaseItems(db, uid, input) {
  const {purchaseId, sharedWalletId = null, mode, edits, expectedTransactionId = null} = input || {};
  if (!id(uid) || !id(purchaseId) || (sharedWalletId !== null && !id(sharedWalletId)) ||
      !['metadata', 'consumption'].includes(mode) || (mode === 'metadata' && !id(expectedTransactionId)) ||
      !Array.isArray(edits) || !edits.length || edits.length > 100 ||
      edits.some(edit => !id(edit?.itemId) || edit.expected?.id !== edit.itemId) ||
      new Set(edits.map(edit => edit.itemId)).size !== edits.length) throw new Error('purchase_item_input_invalid');

  const shared = sharedWalletId !== null;
  const parent = db.doc(shared ? `wallets/${sharedWalletId}` : `users/${uid}`);
  const receiptRef = parent.collection('purchases').doc(purchaseId);
  const bindingRef = db.collection('purchaseFinancialBindings').doc(fingerprint(receiptRef.path));
  const sorted = [...edits].sort((a, b) => a.itemId.localeCompare(b.itemId));
  const commandKey = fingerprint({uid, mode, receiptPath: receiptRef.path,
    expected: sorted.map(edit => [edit.itemId, edit.expected])});
  const digest = fingerprint({edits: sorted, expectedTransactionId});
  const commandRef = bindingRef.collection('itemCommands').doc(commandKey);
  return db.runTransaction(async tx => {
    const [receipt, bindingDoc] = await Promise.all([tx.get(receiptRef), tx.get(bindingRef)]);
    const data = receipt.data();
    if (!data || data.id !== purchaseId || (!shared && data.userId !== uid)) throw new Error('purchase_not_found_in_scope');
    const wallet = shared ? (await tx.get(parent)).data() : null;
    const members = shared && Array.isArray(wallet?.memberIds) ? [...new Set(wallet.memberIds)].sort() : [uid];
    if (shared ? (wallet?.type !== 'shared' || !members.includes(uid) || !members.includes(wallet.ownerId) ||
        !members.includes(data.userId) || members.length < 2 || members.length > 100 ||
        data.walletId !== sharedWalletId || data.scopeId !== `household:${members.join('|')}`) :
      (data.scopeId !== `user:${uid}` || !id(data.walletId))) throw new Error('purchase_scope_denied');
    if (!shared) {
      const key = data.walletId;
      const wallet = (await tx.get(db.doc(key === 'principal' ? `users/${uid}/wallets/principal` : `wallets/${key}`))).data();
      if (!wallet || (wallet.ownerId || (key === 'principal' ? uid : null)) !== uid ||
          (wallet.type || (key === 'principal' ? 'individual' : null)) !== 'individual') throw new Error('purchase_scope_denied');
    }
    await Promise.all(members.map(member => assertOwnerFinancialWritesOpen(db, tx, member)));
    const binding = bindingDoc.data();
    if (!binding) throw new Error('purchase_financial_link_absent');
    if (binding.status === 'ambiguous') throw new Error('purchase_financial_link_ambiguous');
    // This record is Admin-only evidence. Never infer it from a receipt ID,
    // matching item fields, or a transaction selected by the caller.
    if (binding.status !== 'proven' || binding.receiptPath !== receiptRef.path || !id(binding.cardId) || !id(binding.transactionId)) {
      throw new Error('purchase_financial_link_inconsistent');
    }
    const cardRef = db.collection('creditCards').doc(binding.cardId);
    const personalPath = parent.collection('transactions').doc(binding.transactionId).path;
    const globalSoloPath = !shared && data.walletId !== 'principal'
      ? `wallets/${data.walletId}/transactions/${binding.transactionId}` : null;
    const transactionPath = binding.transactionPath ?? personalPath;
    if (transactionPath !== personalPath && transactionPath !== globalSoloPath) {
      throw new Error('purchase_financial_link_inconsistent');
    }
    const transactionRef = db.doc(transactionPath);
    const chargeRef = cardRef.collection('charges').doc(binding.transactionId);
    const opRefs = ['card-purchase', 'balance-card-purchase'].map(kind =>
      db.collection('financialOperations').doc(`${binding.cardId}:${binding.transactionId}:${kind}:v1`));
    const [cardDoc, charge, transaction, command, ...ops] = await Promise.all([
      readWritableCard(db, tx, cardRef), tx.get(chargeRef), tx.get(transactionRef), tx.get(commandRef), ...opRefs.map(ref => tx.get(ref)),
    ]);
    const card = cardDoc.data();
    const opDoc = ops.find(doc => doc.exists);
    const op = opDoc?.data();
    const txData = transaction.data();
    if (!card || (!shared && card.ownerMemberId !== uid) || (shared && (!members.includes(card.ownerMemberId) ||
        (card.ownerMemberId !== uid && (card.sharedWithHousehold !== true || card.householdWalletId !== sharedWalletId))))) {
      throw new Error('purchase_scope_denied');
    }
    if (!transaction.exists) throw new Error('purchase_transaction_missing');
    if (ops.filter(doc => doc.exists).length > 1) throw new Error('purchase_financial_link_ambiguous');
    if (!opDoc || !charge.exists || binding.purchasePath !== chargeRef.path ||
        binding.operationPath !== opDoc.ref.path || op.state !== 'applied' || op.cardId !== binding.cardId ||
        op.operationType !== (opDoc.ref.path === opRefs[0].path ? 'creditCardPurchase' : 'balanceCardPurchase') ||
        charge.data().transactionId !== binding.transactionId || (charge.data().invoiceId ?? null) !== (op.invoiceId ?? null) ||
        op.transactionId !== binding.transactionId || op.transactionPath !== transactionRef.path ||
        txData.id !== binding.transactionId || txData.walletId !== data.walletId || txData.paymentSourceId !== binding.cardId ||
        (mode === 'metadata' && expectedTransactionId !== binding.transactionId)) throw new Error('purchase_financial_link_inconsistent');
    if (command.exists) {
      if (command.data().digest !== digest) throw new Error('purchase_item_replay_conflict');
      return {purchase: data};
    }
    const receiptItems = Array.isArray(data.items) ? data.items.map(item => ({...item})) : [];
    const transactionItems = Array.isArray(txData.items) ? txData.items.map(item => ({...item})) : [];
    for (const {itemId, expected, changes} of sorted) {
      validatePatch(changes, members, mode);
      const receiptMatches = receiptItems.filter(item => item.id === itemId);
      const txMatches = transactionItems.filter(item => item.id === itemId);
      if (receiptMatches.length !== 1 || (mode === 'metadata' && txMatches.length !== 1)) throw new Error('purchase_item_conflict');
      const item = receiptMatches[0];
      // Unknown stored fields are retained; expected model fields are compared
      // without equating missing non-null fields to a value.
      if (!['name', 'quantity', 'unitPrice', 'totalPrice'].every(key => Object.hasOwn(expected, key)) ||
          Object.entries(expected).some(([key, value]) => fingerprint(item[key] ?? null) !== fingerprint(value ?? null))) {
        throw new Error('purchase_item_conflict');
      }
      if (mode === 'metadata') {
        const linked = txMatches[0];
        if (['name', 'brand', 'barcode'].some(key => (linked[key] ?? null) !== (item[key] ?? null))) throw new Error('purchase_item_conflict');
        for (const [key, value] of Object.entries(changes)) {
          linked[key === 'financialCategory' ? 'category' : key === 'financialSubcategory' ? 'subcategory' : key] = value;
        }
      }
      Object.assign(item, changes);
    }
    const updatedAt = new Date().toISOString();
    tx.update(receiptRef, {items: receiptItems, ...(mode === 'metadata' ? {updatedAt} : {})});
    if (mode === 'metadata') tx.update(transactionRef, {items: transactionItems});
    tx.create(commandRef, {digest, uid, mode, createdAt: updatedAt});
    return {purchase: {...data, items: receiptItems, ...(mode === 'metadata' ? {updatedAt} : {})}};
  });
}

module.exports = {mutatePurchaseItems};
