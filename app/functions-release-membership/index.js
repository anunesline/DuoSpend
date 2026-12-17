'use strict';

const IDENTITY_FIELDS = [
  'name', 'normalizedName', 'categoryId', 'categoryName', 'brand',
  'presentation', 'nominalQuantity', 'unit', 'barcode', 'aliases',
];

function normalize(value) {
  return String(value ?? '').trim().toLowerCase().normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '').replace(/\s+/g, ' ');
}

function identityOnly(candidate) {
  if (!candidate || typeof candidate !== 'object') throw new Error('invalid_candidate');
  const product = candidate.product || {};
  const variant = candidate.variant || {};
  if (!String(product.name || '').trim()) throw new Error('missing_product_name');
  if (!String(variant.unit || '').trim()) throw new Error('missing_variant_unit');
  if (!Number.isFinite(Number(variant.nominalQuantity)) || Number(variant.nominalQuantity) <= 0) {
    throw new Error('invalid_nominal_quantity');
  }
  const pick = (source, fields) => Object.fromEntries(fields
    .filter((field) => source[field] !== undefined)
    .map((field) => [field, source[field]]));
  return {
    product: {id: product.id, ...pick(product, ['name', 'normalizedName', 'categoryId', 'categoryName', 'aliases'])},
    variant: {id: variant.id, canonicalProductId: variant.canonicalProductId,
      ...pick(variant, ['brand', 'presentation', 'nominalQuantity', 'unit', 'barcode', 'aliases'])},
  };
}

function reviewDocument({candidatePath, candidate, now}) {
  const identity = identityOnly(candidate);
  return {
    candidatePath,
    submittedBy: String(candidate.submittedBy || ''),
    proposalType: candidate.variant?.canonicalProductId ? 'variant' : 'product',
    status: 'pending',
    product: identity.product,
    variant: identity.variant,
    createdAt: now,
    updatedAt: now,
  };
}

// The production adapter must inject firebase-admin. Keeping the domain
// operations dependency-injected makes this module testable without touching
// a real project or requiring service credentials in the repository.
function createModerationService({db, auth, clock = () => new Date().toISOString()}) {
  if (!db || typeof db.runTransaction !== 'function') throw new Error('firestore_adapter_required');
  if (!auth || typeof auth.verifyIdToken !== 'function') throw new Error('admin_auth_adapter_required');
  const queue = (id) => db.collection('catalogReviewQueue').doc(id);
  const candidateRef = (uid, id) => db.collection('users').doc(uid)
    .collection('catalogCandidates').doc(id);

  return {
    async materialize({uid, candidateId}) {
      return db.runTransaction(async (tx) => {
        const source = candidateRef(uid, candidateId);
        const snapshot = await tx.get(source);
        if (!snapshot.exists) throw new Error('candidate_not_found');
        const data = snapshot.data();
        const target = queue(`${uid}_${candidateId}`);
        const existing = await tx.get(target);
        if (existing.exists) return existing.data();
        const review = reviewDocument({candidatePath: source.path, candidate: data, now: clock()});
        tx.create(target, review);
        tx.update(source, {reviewStatus: 'pending', reviewId: target.id, updatedAt: clock()});
        return review;
      });
    },
    async decide({reviewId, decision, idToken, product, variant, targetProductId, targetVariantId, reason}) {
      const claims = await auth.verifyIdToken(idToken);
      if (claims.admin !== true) throw new Error('admin_authorization_required');
      const adminUid = claims.uid;
      if (!['approve', 'link', 'reject'].includes(decision)) throw new Error('invalid_decision');
      return db.runTransaction(async (tx) => {
        const reviewRef = queue(reviewId);
        const reviewSnap = await tx.get(reviewRef);
        if (!reviewSnap.exists) throw new Error('review_not_found');
        const review = reviewSnap.data();
        if (review.status !== 'pending') return review;
        const now = clock();
        const result = {status: decision === 'reject' ? 'rejected' : 'approved', decidedBy: adminUid, decisionAt: now, reason: reason || null};
        if (decision === 'link') {
          if (!targetProductId) throw new Error('link_target_required');
          const target = await tx.get(db.collection('catalogProducts').doc(targetProductId));
          if (!target.exists || target.data().reviewStatus !== 'published') throw new Error('link_target_not_published');
          if (targetVariantId) {
            const targetVariant = await tx.get(db.collection('catalogProducts').doc(targetProductId).collection('variants').doc(targetVariantId));
            if (!targetVariant.exists || targetVariant.data().reviewStatus !== 'published') throw new Error('link_variant_not_published');
          }
          result.linkedProductId = targetProductId;
          result.linkedVariantId = targetVariantId || null;
        } else if (decision === 'approve') {
          const identity = identityOnly({product: product || review.product, variant: variant || review.variant});
          tx.set(db.collection('catalogProducts').doc(identity.product.id), identity.product, {merge: true});
          if (identity.variant.id) {
            tx.set(db.collection('catalogProducts').doc(identity.product.id).collection('variants').doc(identity.variant.id), identity.variant, {merge: true});
          }
        }
        tx.update(reviewRef, {...result, updatedAt: now});
        const path = String(review.candidatePath || '').split('/');
        const uid = path[1]; const candidateId = path[3];
        if (uid && candidateId) tx.update(candidateRef(uid, candidateId), {reviewStatus: result.status, reviewDecision: result, updatedAt: now});
        tx.create(db.collection('catalogModerationAudit').doc(), {reviewId, ...result});
        return result;
      });
    },
  };
}

module.exports = {IDENTITY_FIELDS, identityOnly, normalize, reviewDocument, createModerationService};

function createPartnerInviteService({db, auth, clock = () => new Date().toISOString(), cardAccessService = null}) {
  if (!db || typeof db.runTransaction !== 'function') throw new Error('firestore_adapter_required');
  if (!auth || typeof auth.verifyIdToken !== 'function') throw new Error('admin_auth_adapter_required');
  const inviteRef = (id) => db.collection('partnerInvites').doc(id);
  const walletRef = (id) => db.collection('wallets').doc(id);

  return {
    async accept({inviteId, idToken}) {
      const claims = await auth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const email = String(claims.email || '').trim().toLowerCase();
      if (!uid) throw new Error('authenticated_uid_required');
      if (!email || claims.email_verified !== true) throw new Error('verified_email_required');

      const result = await db.runTransaction(async (tx) => {
        const inviteReference = inviteRef(inviteId);
        const inviteSnapshot = await tx.get(inviteReference);
        if (!inviteSnapshot.exists) throw new Error('invite_not_found');
        const invite = inviteSnapshot.data();
        if (invite.status === 'accepted' && invite.invitedUserId === uid) {
          return {status: 'accepted', idempotent: true, walletId: invite.walletId};
        }
        if (invite.status !== 'pending') throw new Error('invite_unavailable');
        if (invite.invitedEmail !== email) throw new Error('invite_recipient_mismatch');
        if (invite.expiresAt && String(invite.expiresAt) < clock()) throw new Error('invite_expired');

        const walletReference = walletRef(invite.walletId);
        const walletSnapshot = await tx.get(walletReference);
        if (!walletSnapshot.exists) throw new Error('wallet_not_found');
        const wallet = walletSnapshot.data();
        if (wallet.type !== 'shared') throw new Error('wallet_not_shared');
        if (wallet.ownerId !== invite.inviterUserId) throw new Error('wallet_owner_mismatch');
        if (!Array.isArray(wallet.memberIds) || !wallet.memberIds.includes(wallet.ownerId)) {
          throw new Error('wallet_membership_invalid');
        }
        if (wallet.memberIds.includes(uid)) {
          const members = [...new Set(wallet.memberIds.map(String))].sort();
          const householdReference = db.collection('households').doc(`household:${members.join('|')}`);
          tx.set(householdReference, {id: householdReference.id, walletId: invite.walletId, ownerId: wallet.ownerId, memberIds: members, status: 'active', updatedAt: clock()}, {merge: true});
          tx.update(inviteReference, {invitedUserId: uid, status: 'accepted', acceptedAt: clock(), updatedAt: clock()});
          return {status: 'accepted', idempotent: true, walletId: invite.walletId};
        }

        const now = clock();
        const nextMembers = [...new Set([...wallet.memberIds, uid].map(String))].sort();
        tx.update(walletReference, {memberIds: nextMembers, updatedAt: now});
        const householdReference = db.collection('households').doc(`household:${nextMembers.join('|')}`);
        tx.set(householdReference, {id: householdReference.id, walletId: invite.walletId, ownerId: wallet.ownerId, memberIds: nextMembers, status: 'active', updatedAt: now}, {merge: true});
        tx.update(inviteReference, {invitedUserId: uid, status: 'accepted', acceptedAt: now, updatedAt: now});
        return {status: 'accepted', idempotent: false, walletId: invite.walletId};
      });
      let cardAccess = null;
      if (cardAccessService && typeof cardAccessService.reconcileWalletInternal === 'function') {
        cardAccess = await cardAccessService.reconcileWalletInternal({walletId: result.walletId || null, reconciledBy: uid});
      }
      return {...result, cardAccess};
    },
  };
}

module.exports.createPartnerInviteService = createPartnerInviteService;
module.exports.createCardAccessService = require('./card-access').createCardAccessService;
module.exports.createMembershipService = require('./membership').createMembershipService;

try {
  const {onCall, HttpsError} = require('firebase-functions/v1/https');
  const admin = require('firebase-admin');
  const {FieldValue} = require('firebase-admin/firestore');
  if (!admin.apps.length) admin.initializeApp();
  const adminDb = admin.firestore();
  const adminAuth = admin.auth();
  const cardAccess = module.exports.createCardAccessService({db: adminDb, auth: adminAuth});
  const service = createPartnerInviteService({db: adminDb, auth: adminAuth, cardAccessService: cardAccess});
  const membership = module.exports.createMembershipService({db: adminDb, auth: adminAuth, cardAccessService: cardAccess});
  const sharing = cardAccess;
  const tokenFrom = (context) => {
    if (!context.auth || !context.rawRequest?.headers?.authorization) {
      throw new HttpsError('unauthenticated', 'Authentication is required.');
    }
    return context.rawRequest.headers.authorization.replace(/^Bearer\s+/i, '');
  };
  const call = async (context, work) => {
    try { return await work(tokenFrom(context)); }
    catch (error) { throw new HttpsError('permission-denied', error.message || 'Operation denied.'); }
  };
  module.exports.acceptPartnerInvite = onCall(async (data, context) => {
    return call(context, (idToken) => service.accept({inviteId: String(data?.inviteId || ''), idToken}));
  });
  module.exports.ensureHouseholdDocument = onCall(async (data, context) => {
    return call(context, async (idToken) => {
      const claims = await adminAuth.verifyIdToken(idToken);
      const uid = String(claims.uid || '').trim();
      const walletId = String(data?.walletId || '').trim();
      if (!uid || !walletId) throw new Error('household_wallet_required');
      return adminDb.runTransaction(async (tx) => {
        const walletReference = adminDb.collection('wallets').doc(walletId);
        const walletSnapshot = await tx.get(walletReference);
        if (!walletSnapshot.exists || !walletSnapshot.data()) throw new Error('wallet_not_found');
        const wallet = walletSnapshot.data();
        const members = Array.isArray(wallet.memberIds) ? [...new Set(wallet.memberIds.map(String))].sort() : [];
        if (wallet.type !== 'shared' || wallet.ownerId !== String(wallet.ownerId || '').trim() || !members.includes(uid) || !members.includes(wallet.ownerId)) {
          throw new Error('active_shared_wallet_required');
        }
        const householdId = `household:${members.join('|')}`;
        const householdReference = adminDb.collection('households').doc(householdId);
        const householdSnapshot = await tx.get(householdReference);
        if (householdSnapshot.exists) {
          const existing = householdSnapshot.data() || {};
          if (existing.status !== 'active' || existing.walletId !== walletId || JSON.stringify(existing.memberIds || []) !== JSON.stringify(members)) {
            throw new Error('household_inconsistency_requires_review');
          }
          return {householdId, idempotent: true};
        }
        const now = new Date().toISOString();
        tx.create(householdReference, {id: householdId, walletId, ownerId: wallet.ownerId, memberIds: members, status: 'active', createdAt: now, updatedAt: now});
        return {householdId, idempotent: false};
      });
    });
  });
  module.exports.leaveSharedWallet = onCall(async (data, context) => {
    return call(context, (idToken) => membership.leave({walletId: data?.walletId, idToken}));
  });
  module.exports.removeSharedMember = onCall(async (data, context) => {
    return call(context, (idToken) => membership.removeMember({walletId: data?.walletId, memberId: data?.memberId, idToken}));
  });
  // Release package (membership): only the four membership callables are
  // exported here; the remaining callables of 006f8aa0 were left out.
} catch (error) {
  // Release package: a failure while loading or registering the callables must
  // stop the module load (emulator, deploy analysis and runtime), never leave
  // an empty package that looks like a successful deploy.
  console.error('[functions-release-membership] failed to register the callables:', error);
  throw error;
}

const EXPECTED_CALLABLES = ['acceptPartnerInvite', 'ensureHouseholdDocument', 'leaveSharedWallet', 'removeSharedMember'];
function assertCallablesRegistered(exported, expected = EXPECTED_CALLABLES) {
  const missing = expected.filter((name) => typeof exported?.[name] !== 'function');
  if (missing.length > 0) throw new Error(`release_membership_callables_missing: ${missing.join(', ')}`);
  return true;
}
module.exports.EXPECTED_CALLABLES = EXPECTED_CALLABLES;
module.exports.assertCallablesRegistered = assertCallablesRegistered;
assertCallablesRegistered(module.exports);
