'use strict';

const {isDeepStrictEqual} = require('node:util');
const {assertOwnerFinancialWritesOpen} = require('./card-lifecycle');

const fields = new Set('id userId walletId scopeId merchantId merchantName financialCategory financialSubcategory items subtotal discount total purchaseDate createdAt updatedAt'.split(' '));
const validId = value => typeof value === 'string' && value.length > 0 && value.length <= 256 && value === value.trim() && !value.includes('/') && value !== '.' && value !== '..';

async function savePurchase(db, uid, purchase) {
  if (!validId(uid) || !purchase || !validId(purchase.id) || !validId(purchase.walletId) ||
      purchase.userId !== uid || Object.keys(purchase).some(key => !fields.has(key)) ||
      !Array.isArray(purchase.items) || purchase.items.length === 0 ||
      !Number.isFinite(purchase.total) || purchase.total <= 0 ||
      !Number.isFinite(Date.parse(purchase.purchaseDate))) {
    throw new Error('purchase_input_invalid');
  }
  const scope = purchase.scopeId;
  const shared = typeof scope === 'string' && scope.startsWith('household:');
  if (!shared && scope != null && scope !== `user:${uid}`) throw new Error('purchase_scope_denied');
  const user = db.collection('users').doc(uid);
  const wallet = purchase.walletId === 'principal'
    ? user.collection('wallets').doc('principal') : db.collection('wallets').doc(purchase.walletId);
  const reference = (shared ? wallet : user).collection('purchases').doc(purchase.id);
  return db.runTransaction(async tx => {
    const walletData = (await tx.get(wallet)).data();
    if (!walletData) throw new Error('purchase_scope_denied');
    let members = [uid];
    if (shared) {
      members = Array.isArray(walletData.memberIds) ? [...new Set(walletData.memberIds)].sort() : [];
      if (purchase.walletId === 'principal' || walletData.type !== 'shared' || members.length < 2 || members.length > 100 ||
          !members.includes(uid) || !members.includes(walletData.ownerId) || scope !== `household:${members.join('|')}`) {
        throw new Error('purchase_scope_denied');
      }
    } else if ((walletData.ownerId || (purchase.walletId === 'principal' ? uid : null)) !== uid ||
               (walletData.type || (purchase.walletId === 'principal' ? 'individual' : null)) !== 'individual') {
      throw new Error('purchase_scope_denied');
    }
    await Promise.all(members.map(member => assertOwnerFinancialWritesOpen(db, tx, member)));
    const existing = await tx.get(reference);
    if (existing.exists) {
      if (!isDeepStrictEqual(existing.data(), purchase)) throw new Error('purchase_replay_conflict');
      return {created: false};
    }
    // This creates a standalone receipt. Client input never attests a link
    // to a transaction, charge, or financial operation.
    tx.create(reference, purchase);
    return {created: true};
  });
}

async function requestPurchaseDeletion(db, uid, purchaseId) {
  if (!validId(uid) || !validId(purchaseId)) throw new Error('purchase_input_invalid');
  return db.runTransaction(async tx => {
    await assertOwnerFinancialWritesOpen(db, tx, uid);
    const receipt = await tx.get(db.doc(`users/${uid}/purchases/${purchaseId}`));
    if (!receipt.exists || receipt.data().userId !== uid ||
        (receipt.data().scopeId != null && receipt.data().scopeId !== `user:${uid}`)) {
      throw new Error('purchase_not_found_in_personal_scope');
    }
    // The legacy receipt has no authoritative reverse index that proves the
    // absence of financial references. Neither a missing field nor its ID
    // can establish independence, so this endpoint never deletes it.
    throw new Error('purchase_deletion_history_unverified');
  });
}

module.exports = {savePurchase, requestPurchaseDeletion};
