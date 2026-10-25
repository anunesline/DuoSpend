'use strict';

function createMembershipService({db, auth, cardAccessService = null, clock = () => new Date().toISOString()}) {
  if (!db || typeof db.runTransaction !== 'function') throw new Error('firestore_adapter_required');
  if (!auth || typeof auth.verifyIdToken !== 'function') throw new Error('admin_auth_adapter_required');

  async function claimsFor(idToken) {
    const claims = await auth.verifyIdToken(idToken);
    const uid = String(claims.uid || '').trim();
    if (!uid) throw new Error('authenticated_uid_required');
    return {...claims, uid};
  }

  async function changeMembership({walletId, targetMemberId, idToken, voluntary}) {
    const claims = await claimsFor(idToken);
    const normalizedWalletId = String(walletId || '').trim();
    if (!normalizedWalletId) throw new Error('wallet_id_required');

    const result = await db.runTransaction(async (tx) => {
      const reference = db.collection('wallets').doc(normalizedWalletId);
      const snapshot = await tx.get(reference);
      if (!snapshot.exists) throw new Error('wallet_not_found');
      const wallet = snapshot.data() || {};
      const members = Array.isArray(wallet.memberIds) ? [...new Set(wallet.memberIds.map(String))] : [];
      if (wallet.type !== 'shared' || !members.includes(claims.uid)) throw new Error('shared_membership_required');

      const target = voluntary ? claims.uid : String(targetMemberId || '').trim();
      if (!target) throw new Error('target_member_required');
      if (!members.includes(target)) return {walletId: normalizedWalletId, idempotent: true, removedMemberId: target};
      if (target === wallet.ownerId) throw new Error('owner_cannot_be_removed');
      if (!voluntary && wallet.ownerId !== claims.uid) throw new Error('wallet_owner_required');

      const nextMembers = members.filter((member) => member !== target);
      const now = clock();
      tx.update(reference, {memberIds: nextMembers, updatedAt: now});
      const closedId = `household:${members.slice().sort().join('|')}`;
      tx.set(db.collection('households').doc(closedId), {id: closedId, walletId: normalizedWalletId, ownerId: wallet.ownerId, memberIds: members, status: 'closed', updatedAt: now}, {merge: true});
      if (nextMembers.length > 0) {
        const activeMembersId = `household:${nextMembers.slice().sort().join('|')}`;
        tx.set(db.collection('households').doc(activeMembersId), {id: activeMembersId, walletId: normalizedWalletId, ownerId: wallet.ownerId, memberIds: nextMembers, status: 'active', updatedAt: now}, {merge: true});
      }
      return {walletId: normalizedWalletId, idempotent: false, removedMemberId: target};
    });

    if (cardAccessService?.reconcileWalletInternal) {
      result.cardAccess = await cardAccessService.reconcileWalletInternal({walletId: normalizedWalletId, reconciledBy: claims.uid});
    }
    return result;
  }

  return {
    async leave({walletId, idToken}) {
      return changeMembership({walletId, idToken, voluntary: true});
    },
    async removeMember({walletId, memberId, idToken}) {
      return changeMembership({walletId, targetMemberId: memberId, idToken, voluntary: false});
    },
  };
}

module.exports = {createMembershipService};
