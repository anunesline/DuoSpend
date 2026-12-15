'use strict';

const {fingerprint, amountToCents} = require('./financial-ledger');
const {assertOwnerFinancialWritesOpen} = require('./card-lifecycle');

const receiptFields = new Set('id userId walletId scopeId merchantId merchantName financialCategory financialSubcategory items subtotal discount total purchaseDate createdAt updatedAt'.split(' '));
const validId = value => typeof value === 'string' && value.length > 0 && value.length <= 256 && value === value.trim() && !value.includes('/') && !['.', '..'].includes(value);

async function planCardReceipt(db, tx, {
  receipt, uid, wallet, walletId, purchase, cardRef, chargeRef, transactionRef, operationRef,
  chargeSnapshot, transactionSnapshot, operationSnapshot,
}) {
  if (receipt === undefined) return null;
  const shared = wallet.type === 'shared';
  const members = shared && Array.isArray(wallet.memberIds) ? [...new Set(wallet.memberIds)].sort() : [uid];
  const scopeId = shared ? `household:${members.join('|')}` : `user:${uid}`;
  if (!receipt || !validId(receipt.id) || receipt.userId !== uid || receipt.walletId !== walletId || receipt.scopeId !== scopeId ||
      (shared && (members.length < 2 || members.length > 100 || !members.includes(uid))) ||
      Object.keys(receipt).some(key => !receiptFields.has(key)) || purchase.isInstallment === true || purchase.isRecurring === true ||
      !Array.isArray(receipt.items) || !receipt.items.length || receipt.items.length > 400 ||
      !Array.isArray(purchase.items) || receipt.items.length !== purchase.items.length ||
      !Number.isFinite(receipt.total) ||
      !Number.isFinite(Date.parse(receipt.purchaseDate)) || Date.parse(receipt.purchaseDate) !== Date.parse(purchase.date) ||
      amountToCents(receipt.total, 'receipt_total') !== amountToCents(purchase.value, 'purchase_amount')) {
    throw new Error('card_receipt_context_inconsistent');
  }
  const txItems = new Map(purchase.items.map(item => [item?.id, item]));
  if (txItems.size !== purchase.items.length || new Set(receipt.items.map(item => item?.id)).size !== receipt.items.length ||
      receipt.items.some(item => {
        const other = txItems.get(item?.id);
        return !validId(item?.id) || !other || item.purchaseId !== receipt.id || other.transactionId !== transactionRef.id ||
          !['quantity', 'unitPrice', 'totalPrice'].every(key => Number.isFinite(item[key]) && item[key] >= 0) || item.quantity <= 0 ||
          ['name', 'brand', 'barcode', 'quantity', 'unit', 'unitPrice', 'totalPrice'].some(key => (item[key] ?? null) !== (other[key] ?? null));
      })) throw new Error('card_receipt_items_inconsistent');

  const receiptRef = db.doc(`${shared ? `wallets/${walletId}` : `users/${uid}`}/purchases/${receipt.id}`);
  const proofRef = db.collection('purchaseFinancialBindings').doc(fingerprint(receiptRef.path));
  const otherSuffix = operationRef.id.endsWith(':balance-card-purchase:v1') ? 'card-purchase' : 'balance-card-purchase';
  const alternate = db.collection('financialOperations').doc(`${cardRef.id}:${transactionRef.id}:${otherSuffix}:v1`);
  const [receiptSnap, proofSnap, alternateSnap] = await Promise.all([
    tx.get(receiptRef), tx.get(proofRef), tx.get(alternate),
    ...members.map(member => assertOwnerFinancialWritesOpen(db, tx, member)),
  ]);
  if (alternateSnap.exists) throw new Error('card_receipt_operation_ambiguous');
  const proof = {
    status: 'proven', receiptPath: receiptRef.path, purchasePath: chargeRef.path, operationPath: operationRef.path,
    transactionPath: transactionRef.path, cardId: cardRef.id, transactionId: transactionRef.id,
    actorUserId: uid, evidenceVersion: 1, source: 'atomicCardPurchase',
    creationFingerprint: fingerprint({receipt, transaction: purchase}),
  };
  if (chargeSnapshot.exists) {
    const persisted = proofSnap.data();
    const operation = operationSnapshot.data();
    if (!receiptSnap.exists || !transactionSnapshot.exists || !persisted ||
        Object.entries(proof).some(([key, expected]) => persisted[key] !== expected) ||
        operation?.state !== 'applied' || operation.transactionPath !== transactionRef.path ||
        operation.cardId !== cardRef.id || operation.transactionId !== transactionRef.id) {
      throw new Error('card_receipt_replay_conflict');
    }
    return null;
  }
  if (receiptSnap.exists || proofSnap.exists || operationSnapshot.exists || transactionSnapshot.exists) {
    throw new Error('card_receipt_existing_unverified');
  }
  return {
    write(now) {
      tx.create(receiptRef, receipt);
      tx.create(proofRef, {...proof, createdAt: now});
    },
  };
}

module.exports = {planCardReceipt};
