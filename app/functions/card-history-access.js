'use strict';

// A projection is a lookup aid. Live membership and the card's current
// sharing relationship are the authorization source.
async function canReadCardHistory({read, db, card, cardId, uid, access}) {
  if (card.ownerMemberId === uid) return true;
  const walletId = card.householdWalletId;
  if (card.sharedWithHousehold !== true || typeof walletId !== 'string' ||
      !walletId || walletId.includes('/') || access?.status !== 'active' ||
      access.authorizedUid !== uid || access.cardId !== cardId ||
      access.ownerMemberId !== card.ownerMemberId || access.householdWalletId !== walletId) return false;
  const wallet = (await read(db.collection('wallets').doc(walletId))).data();
  return wallet?.type === 'shared' && Array.isArray(wallet.memberIds) &&
    wallet.memberIds.includes(uid) && wallet.memberIds.includes(card.ownerMemberId);
}

async function readCardPurchases(db, {cardId, uid, invoiceId, scopeWalletId, pageSize, afterChargeId}) {
  if ((pageSize !== undefined && (!Number.isInteger(pageSize) || pageSize < 1 || pageSize > 50)) ||
      (afterChargeId !== undefined && (pageSize === undefined || typeof afterChargeId !== 'string' ||
        !afterChargeId || afterChargeId.includes('/')))) {
    throw new Error('card_purchase_history_page_invalid');
  }
  return db.runTransaction(async (tx) => {
    const cardRef = db.collection('creditCards').doc(cardId);
    const accessRef = db.collection('creditCardAccess').doc(uid).collection('cards').doc(cardId);
    const [cardDoc, accessDoc] = await Promise.all([tx.get(cardRef), tx.get(accessRef)]);
    if (!cardDoc.exists || cardDoc.data()?.ownerMemberId !== uid || !await canReadCardHistory({
      read: (ref) => tx.get(ref), db, card: cardDoc.data(), cardId, uid, access: accessDoc.data(),
    }) || (invoiceId && cardDoc.data().ownerMemberId !== uid)) {
      throw new Error('card_purchase_history_access_denied');
    }
    const card = cardDoc.data();
    const charges = cardRef.collection('charges');
    let query = invoiceId ? charges.where('invoiceId', '==', invoiceId) : charges;
    if (pageSize !== undefined) {
      query = query.orderBy('__name__');
      if (afterChargeId !== undefined) query = query.startAfter(charges.doc(afterChargeId));
      query = query.limit(pageSize + 1);
    }
    const snapshot = await tx.get(query);
    const rows = pageSize === undefined ? snapshot.docs : snapshot.docs.slice(0, pageSize);
    const operationRefs = (id) => ['card-purchase', 'balance-card-purchase'].map(kind =>
      db.collection('financialOperations').doc(`${cardId}:${id}:${kind}:v1`));
    const batch = pageSize !== undefined && rows.length
      ? await tx.getAll(...rows.flatMap(row => operationRefs(row.id))) : null;
    const wallets = new Map();
    const transactions = [];
    const links = [];
    for (const [index, chargeDoc] of rows.entries()) {
      const charge = chargeDoc.data();
      const id = chargeDoc.id;
      const operations = batch ? batch.slice(index * 2, index * 2 + 2) :
        await Promise.all(operationRefs(id).map(ref => tx.get(ref)));
      const present = operations.filter(operation => operation.exists);
      const operation = present[0]?.data();
      if (!present.length || (present.length === 1 && !operation.transactionPath)) {
        links.push({status: 'absent'});
        continue;
      }
      const path = typeof operation.transactionPath === 'string' ? operation.transactionPath.split('/') : [];
      if (present.length !== 1 || path.length !== 4 || path[2] !== 'transactions' || path[3] !== id ||
          !['users', 'wallets'].includes(path[0]) || !path[1] ||
          !['creditCardPurchase', 'balanceCardPurchase'].includes(operation.operationType) ||
          operation.state !== 'applied' ||
          operation.cardId !== cardId || operation.transactionId !== id ||
          (charge.transactionId && charge.transactionId !== id) ||
          (charge.invoiceId || null) !== (operation.invoiceId || null)) {
        links.push({status: 'ambiguous'});
        continue;
      }
      if (path[0] === 'users' ? path[1] !== uid :
        (card.ownerMemberId !== uid && path[1] !== card.householdWalletId)) {
        links.push({status: 'unavailable'});
        continue;
      }
      if (scopeWalletId && scopeWalletId !== (path[0] === 'users' ? 'principal' : path[1])) continue;
      if (path[0] === 'wallets') {
        if (!wallets.has(path[1])) {
          wallets.set(path[1], (await tx.get(db.collection('wallets').doc(path[1]))).data());
        }
        const wallet = wallets.get(path[1]);
        if (!(wallet?.type === 'shared' ? Array.isArray(wallet.memberIds) && wallet.memberIds.includes(uid) :
          wallet?.type === 'individual' && wallet.ownerId === uid)) {
          links.push({status: 'unavailable'});
          continue;
        }
      }
      const transaction = (await tx.get(db.doc(operation.transactionPath))).data();
      if (!transaction || (transaction.id && transaction.id !== id) || transaction.paymentSourceId !== cardId ||
          transaction.walletId !== (path[0] === 'users' ? 'principal' : path[1])) {
        links.push({status: 'ambiguous'});
        continue;
      }
      // Omit the locator and all evidence rows from the client response.
      transactions.push({...transaction, id});
      links.push({status: 'proven'});
    }
    return {transactions, links, ...(pageSize === undefined ? {} : {
      nextAfterChargeId: snapshot.size > rows.length ? rows.at(-1).id : null,
    })};
  });
}

module.exports = {canReadCardHistory, readCardPurchases};
