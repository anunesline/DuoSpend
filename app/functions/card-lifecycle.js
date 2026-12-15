'use strict';

async function assertOwnerFinancialWritesOpen(db, tx, ownerId) {
  if (typeof ownerId !== 'string' || !ownerId || ownerId.includes('/')) {
    throw new Error('card_owner_invalid');
  }
  const reset = await tx.get(db.collection('personalFinancialResets').doc(ownerId));
  if (reset.exists && reset.data()?.status !== 'completed') {
    throw new Error('personal_financial_reset_in_progress');
  }
}

async function readWritableCard(db, tx, cardRef) {
  const [card, lifecycle] = await Promise.all([
    tx.get(cardRef),
    tx.get(db.collection('cardLifecycle').doc(cardRef.id)),
  ]);
  if (lifecycle.exists) {
    const state = lifecycle.data();
    if (!card.exists || state.cardId !== cardRef.id || state.ownerMemberId !== card.data().ownerMemberId ||
        state.origin !== 'backendRegistration' || state.state !== 'active') {
      throw new Error('card_lifecycle_write_blocked');
    }
  }
  if (card.exists) await assertOwnerFinancialWritesOpen(db, tx, card.data().ownerMemberId);
  // Legacy cards can keep their current financial operations. A missing or
  // unverified record never attests eligibility for destructive operations.
  return card;
}

module.exports = {assertOwnerFinancialWritesOpen, readWritableCard};
