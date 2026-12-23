import assert from 'node:assert/strict';
import {after, before, beforeEach, test} from 'node:test';
import {readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {spawnSync} from 'node:child_process';
import {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} from '@firebase/rules-unit-testing';
import {
  collection,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  query,
  orderBy,
  limit,
  serverTimestamp,
  setDoc,
  updateDoc,
  writeBatch,
  runTransaction,
} from 'firebase/firestore';

const projectId = 'demo-goalx-rules';
const ownerId = 'owner-user';
const otherUserId = 'other-user';
const goalUuid = '11111111-1111-4111-8111-111111111111';
const occurrenceUuid = '22222222-2222-4222-8222-222222222222';
const accountUuid = '33333333-3333-4333-8333-333333333333';
const absentAccountUuid = '44444444-4444-4444-8444-444444444444';
const transactionUuid = '55555555-5555-4555-8555-555555555555';
const secondTransactionUuid = '66666666-6666-4666-8666-666666666666';

let environment;

const passwordClaims = {firebase: {sign_in_provider: 'password'}};
const anonymousClaims = {firebase: {sign_in_provider: 'anonymous'}};

function contentReport(overrides = {}) {
  return {messageId: 'saved-response-1', response: 'Selected fictional response',
    responseTruncated: false, details: 'Misleading financial guidance',
    createdAt: serverTimestamp(), ...overrides};
}

test('AI reports accept owner delivery and deny enumeration, edits and cross-owner access', async () => {
  const owner = environment.authenticatedContext(ownerId, passwordClaims).firestore();
  const other = environment.authenticatedContext(otherUserId, passwordClaims).firestore();
  const path = `users/${ownerId}/ai_content_reports/report-1`;
  await assertSucceeds(setDoc(doc(owner, path), contentReport()));
  assert.equal((await assertSucceeds(getDoc(doc(owner, path)))).data().details,
    'Misleading financial guidance');
  await assertFails(getDoc(doc(other, path)));
  await assertFails(setDoc(doc(other, path.replace('report-1', 'report-2')), contentReport()));
  await assertFails(getDocs(collection(owner, `users/${ownerId}/ai_content_reports`)));
  await assertFails(updateDoc(doc(owner, path), {details: 'Changed'}));
  await assertFails(deleteDoc(doc(owner, path)));
});

test('AI reports reject anonymous, signed-out and deleted accounts', async () => {
  for (const context of [environment.unauthenticatedContext(),
    environment.authenticatedContext(ownerId, anonymousClaims)]) {
    await assertFails(setDoc(doc(context.firestore(),
      `users/${ownerId}/ai_content_reports/blocked`), contentReport()));
  }
  await environment.withSecurityRulesDisabled(async context => {
    await setDoc(doc(context.firestore(), `account_deletions/${ownerId}`), {status: 'requested'});
  });
  const owner = environment.authenticatedContext(ownerId, passwordClaims).firestore();
  await assertFails(setDoc(doc(owner, `users/${ownerId}/ai_content_reports/deleted`), contentReport()));
});

test('AI reports reject empty, oversized, forged-time and unreviewed fields', async () => {
  const owner = environment.authenticatedContext(ownerId, passwordClaims).firestore();
  for (const overrides of [{response: ''}, {response: 'x'.repeat(16001)},
    {details: ''}, {details: 'x'.repeat(1001)}, {messageId: ''},
    {createdAt: 1}, {responseTruncated: 'false'}, {transcript: 'Not approved'}]) {
    await assertFails(setDoc(doc(owner, `users/${ownerId}/ai_content_reports/invalid`),
      contentReport(overrides)));
  }
});

function goal(overrides = {}) {
  return {
    uuid: goalUuid,
    title: 'Home loan EMI reserve',
    targetAmount: 120000,
    goalMode: 'recurringObligation',
    cycleTargetAmount: 10000,
    recurrenceFrequency: 'monthly',
    recurrenceInterval: 1,
    recurrenceAnchorDate: '2026-08-19T00:00:00.000Z',
    recurrenceEndType: 'ongoing',
    fundingFrequency: 'manual',
    carryForward: true,
    remindersMuted: false,
    scheduleVersion: 1,
    completed: false,
    ...overrides,
  };
}

function occurrence(overrides = {}) {
  return {
    uuid: occurrenceUuid,
    goalUuid,
    cycleKey: 'v1:2026-08-19',
    windowStart: '2026-07-20T00:00:00.000Z',
    dueDate: '2026-08-19T00:00:00.000Z',
    targetAmount: 10000,
    status: 'open',
    fulfilledAmount: 0,
    fulfilledAt: null,
    scheduleVersion: 1,
    createdAt: '2026-07-21T00:00:00.000Z',
    updatedAt: '2026-07-21T00:00:00.000Z',
    ...overrides,
  };
}

function account(overrides = {}) {
  return {
    uuid: accountUuid,
    name: 'Manual savings account',
    currentBalance: 12000,
    archived: false,
    deletedAt: null,
    ...overrides,
  };
}

function transaction(overrides = {}) {
  return {
    uuid: transactionUuid,
    accountUuid,
    goalUuid,
    amount: 1000,
    transactionType: 'credit',
    deletedAt: null,
    ...overrides,
  };
}

function firestoreFor(userId, claims = passwordClaims) {
  return environment.authenticatedContext(userId, claims).firestore();
}

function occurrenceRef(db, userId = ownerId) {
  return doc(db, `users/${userId}/goal_occurrences/${occurrenceUuid}`);
}

function accountRef(db, userId = ownerId, uuid = accountUuid) {
  return doc(db, `users/${userId}/accounts/${uuid}`);
}

function transactionRef(db, uuid = transactionUuid, userId = ownerId) {
  return doc(db, `users/${userId}/transactions/${uuid}`);
}

function allowanceRefs(db, userId = ownerId) {
  const userPath = `users/${userId}`;
  return {
    credits: doc(db, `${userPath}/billing/credits`),
    legacyLedger: doc(db, `${userPath}/billing/credits/ledger/legacy-entry`),
    day: doc(db, `${userPath}/saathi_allowance_days/2026-10-06`),
    request: doc(db, `${userPath}/saathi_requests/request-1`),
    result: doc(db, `${userPath}/saathi_request_results/request-1`),
    usageLedger: doc(db, `${userPath}/saathi_usage_ledger/request-1`),
  };
}

function waitlistRef(db, userId = ownerId, interestId = 'current') {
  return doc(db, `users/${userId}/saathi_subscription_interest/${interestId}`);
}

function waitlist(overrides = {}) {
  return {
    userId: ownerId,
    email: 'saathi-interest@example.com',
    active: true,
    emailConsent: true,
    source: 'ai_usage',
    schemaVersion: 1,
    createdAt: serverTimestamp(),
    updatedAt: serverTimestamp(),
    ...overrides,
  };
}

async function seedAllowanceDocs() {
  await environment.withSecurityRulesDisabled(async (context) => {
    const refs = allowanceRefs(context.firestore());
    await setDoc(refs.credits, {dailyCreditsRemaining: 5});
    await setDoc(refs.legacyLedger, {type: 'usage', delta: -1});
    await setDoc(refs.day, {remaining: 5});
    await setDoc(refs.request, {status: 'succeeded'});
    await setDoc(refs.result, {result: {text: 'private'}, expiresAt: new Date()});
    await setDoc(refs.usageLedger, {type: 'usage', delta: -1});
  });
}

async function seedParent(parent = goal()) {
  await environment.withSecurityRulesDisabled(async (context) => {
    await setDoc(
      doc(context.firestore(), `users/${ownerId}/savings_goals/${goalUuid}`),
      parent,
    );
  });
}

async function seedAccount(owner = ownerId, value = account()) {
  await environment.withSecurityRulesDisabled(async (context) => {
    await setDoc(accountRef(context.firestore(), owner, value.uuid), value);
  });
}

before(async () => {
  environment = await initializeTestEnvironment({
    projectId,
    firestore: {
      rules: await readFile(resolve('../firestore.rules'), 'utf8'),
    },
  });
});

beforeEach(async () => {
  await environment.clearFirestore();
});

test('step-up is optional and only accepts supported recurring contribution growth', async () => {
  const db = environment.authenticatedContext(ownerId, passwordClaims).firestore();
  const ref = doc(db, `users/${ownerId}/savings_goals/${goalUuid}`);
  await assertSucceeds(setDoc(ref, goal()));
  for (const months of [1, 12]) {
    await assertSucceeds(setDoc(ref, goal({goalMode:'recurringContribution', stepUpPercent:10, stepUpIntervalMonths:months, stepUpAnchorDate:'2026-08-19T00:00:00.000'})));
  }
  for (const fields of [
    {stepUpPercent:0, stepUpIntervalMonths:12},
    {stepUpPercent:101, stepUpIntervalMonths:12},
    {stepUpPercent:10, stepUpIntervalMonths:6},
    {stepUpPercent:10},
    {stepUpPercent:10, stepUpIntervalMonths:12, stepUpAnchorDate:'invalid'},
    {goalMode:'recurringObligation',stepUpPercent:10,stepUpIntervalMonths:12},
  ]) await assertFails(setDoc(ref, goal({goalMode:'recurringContribution',...fields})));
});

after(async () => {
  await environment.cleanup();
});

test('deletion markers deny cached-owner access and profile resurrection', async () => {
  const owner = environment.authenticatedContext(ownerId, passwordClaims).firestore();
  const other = environment.authenticatedContext(otherUserId, passwordClaims).firestore();
  for (const status of ['requested', 'completed']) {
    await environment.withSecurityRulesDisabled(async (context) => {
      await setDoc(doc(context.firestore(), `account_deletions/${ownerId}`), {status});
      await setDoc(doc(context.firestore(), `user_profiles/${ownerId}`), {name: 'Deleted owner'});
      await setDoc(doc(context.firestore(), `user_profiles/${otherUserId}`), {name: 'Other owner'});
    });
    await assertFails(getDoc(doc(owner, `user_profiles/${ownerId}`)));
    await assertFails(setDoc(doc(owner, `user_profiles/${ownerId}`), {name: 'Resurrected'}));
    await assertFails(getDoc(doc(owner, `users/${ownerId}`)));
    await assertFails(getDoc(doc(owner, `users/${ownerId}/accounts/${accountUuid}`)));
    await assertFails(deleteDoc(doc(owner, `account_deletions/${ownerId}`)));
    await assertSucceeds(getDoc(doc(other, `user_profiles/${otherUserId}`)));
  }
});

test('owner can create, read, fulfill, and delete an occurrence', async () => {
  await seedParent();
  const db = firestoreFor(ownerId);
  const ref = occurrenceRef(db);

  await assertSucceeds(setDoc(ref, occurrence()));
  await assertSucceeds(getDoc(ref));
  await assertSucceeds(updateDoc(ref, {
    status: 'fulfilled',
    fulfilledAmount: 10000,
    fulfilledAt: '2026-08-19T06:00:00.000Z',
    updatedAt: '2026-08-19T06:00:00.000Z',
  }));
  await assertSucceeds(deleteDoc(ref));
});

test('unauthenticated, anonymous, and cross-user access is denied', async () => {
  await seedParent();
  const ownerDb = firestoreFor(ownerId);
  await assertSucceeds(setDoc(occurrenceRef(ownerDb), occurrence()));

  const guestDb = environment.unauthenticatedContext().firestore();
  const anonymousDb = firestoreFor(ownerId, anonymousClaims);
  const otherDb = firestoreFor(otherUserId);

  await assertFails(getDoc(occurrenceRef(guestDb)));
  await assertFails(setDoc(occurrenceRef(anonymousDb), occurrence()));
  await assertFails(getDoc(occurrenceRef(otherDb)));
  await assertFails(setDoc(occurrenceRef(otherDb), occurrence()));
});

test('occurrence requires a valid active recurring parent', async () => {
  const db = firestoreFor(ownerId);
  await assertFails(setDoc(occurrenceRef(db), occurrence()));

  await seedParent(goal({goalMode: 'oneTime'}));
  await assertFails(setDoc(occurrenceRef(db), occurrence()));

  await environment.clearFirestore();
  await seedParent(goal({completed: true}));
  await assertFails(setDoc(occurrenceRef(db), occurrence()));
});

test('identity, schedule, and amount fields are immutable', async () => {
  await seedParent();
  const db = firestoreFor(ownerId);
  const ref = occurrenceRef(db);
  await assertSucceeds(setDoc(ref, occurrence()));

  await assertFails(updateDoc(ref, {
    cycleKey: 'v2:2026-08-19',
    scheduleVersion: 2,
  }));
  await assertFails(updateDoc(ref, {dueDate: '2026-08-20T00:00:00.000Z'}));
  await assertFails(updateDoc(ref, {targetAmount: 20000}));
});

test('invalid status transitions and amounts are denied', async () => {
  await seedParent();
  const db = firestoreFor(ownerId);
  const ref = occurrenceRef(db);

  await assertFails(setDoc(ref, occurrence({targetAmount: 0})));
  await assertFails(setDoc(ref, occurrence({status: 'paid'})));
  await assertFails(setDoc(ref, occurrence({
    status: 'fulfilled',
    fulfilledAmount: 5000,
    fulfilledAt: '2026-08-19T06:00:00.000Z',
  })));
});

test('completed recurring parent blocks occurrence mutation and deletion', async () => {
  await seedParent();
  const db = firestoreFor(ownerId);
  const ref = occurrenceRef(db);
  await assertSucceeds(setDoc(ref, occurrence()));

  await environment.withSecurityRulesDisabled(async (context) => {
    await updateDoc(
      doc(context.firestore(), `users/${ownerId}/savings_goals/${goalUuid}`),
      {completed: true},
    );
  });

  await assertFails(updateDoc(ref, {updatedAt: '2026-07-22T00:00:00.000Z'}));
  await assertFails(deleteDoc(ref));
  assert.equal((await getDoc(ref)).exists(), true);
});

test('owner transaction requires its own active account and permits valid history', async () => {
  await seedParent(goal({goalMode: 'oneTime'}));
  await seedAccount();
  const db = firestoreFor(ownerId);
  const ref = transactionRef(db);

  await assertSucceeds(setDoc(ref, transaction()));
  await assertSucceeds(getDoc(ref));
  await assertSucceeds(updateDoc(ref, {amount: 1500}));
  await assertSucceeds(updateDoc(accountRef(db), {archived: true}));
  await assertSucceeds(setDoc(transactionRef(db, secondTransactionUuid),
    transaction({uuid: secondTransactionUuid})));
  await assertSucceeds(deleteDoc(ref));
});

test('transaction cannot reference a missing or another user account', async () => {
  await seedParent(goal({goalMode: 'oneTime'}));
  const ownerDb = firestoreFor(ownerId);
  const ref = transactionRef(ownerDb);
  await assertFails(setDoc(ref, transaction()));
  await seedAccount(otherUserId);
  await assertFails(setDoc(ref, transaction()));
  assert.equal((await getDoc(ref)).exists(), false);

  await seedAccount();
  await assertFails(setDoc(transactionRef(
    firestoreFor(ownerId, anonymousClaims)), transaction()));
  await assertFails(setDoc(transactionRef(
    firestoreFor(otherUserId), transactionUuid, ownerId), transaction()));
});

test('soft-deleted account allows transaction retirement but not active writes', async () => {
  await seedParent(goal({goalMode: 'oneTime'}));
  await seedAccount();
  const db = firestoreFor(ownerId);
  const ref = transactionRef(db);
  await assertSucceeds(setDoc(ref, transaction()));
  await assertSucceeds(updateDoc(accountRef(db),
    {deletedAt: '2026-10-06T00:00:00.000Z'}));

  await assertFails(setDoc(transactionRef(db, secondTransactionUuid),
    transaction({uuid: secondTransactionUuid})));
  await assertFails(updateDoc(ref, {amount: 2000}));
  await assertSucceeds(updateDoc(ref,
    {deletedAt: '2026-10-06T00:01:00.000Z'}));
  await assertFails(updateDoc(ref, {deletedAt: null}));
});

test('an existing orphan transaction can be tombstoned without reassignment', async () => {
  await seedParent(goal({goalMode: 'oneTime'}));
  await seedAccount();
  const db = firestoreFor(ownerId);
  const ref = transactionRef(db);
  await assertSucceeds(setDoc(ref, transaction()));
  await assertFails(deleteDoc(accountRef(db)));
  await environment.withSecurityRulesDisabled(async (context) => {
    await deleteDoc(accountRef(context.firestore()));
  });
  assert.equal((await getDoc(ref)).exists(), true);

  await assertFails(updateDoc(ref, {amount: 2000}));
  await assertFails(updateDoc(ref, {
    amount: 2000,
    deletedAt: '2026-10-06T00:01:00.000Z',
  }));
  await assertFails(updateDoc(ref, {
    accountUuid: absentAccountUuid,
    deletedAt: '2026-10-06T00:01:00.000Z',
  }));
  await assertSucceeds(updateDoc(ref,
    {
      deletedAt: '2026-10-06T00:01:00.000Z',
      updated_at: '2026-10-06T00:01:00.000Z',
    }));
  await assertFails(setDoc(transactionRef(db, secondTransactionUuid),
    transaction({uuid: secondTransactionUuid,
      deletedAt: '2026-10-06T00:02:00.000Z'})));
});

test('legacy allowance balance and ledger are owner-readable and client-write-denied', async () => {
  const ownerDb = firestoreFor(ownerId);
  const ownerRefs = allowanceRefs(ownerDb);
  const actors = [
    ownerDb,
    firestoreFor(ownerId, anonymousClaims),
    firestoreFor(otherUserId),
    environment.unauthenticatedContext().firestore(),
  ];

  for (const db of actors) {
    const refs = allowanceRefs(db);
    await assertFails(setDoc(refs.credits, {dailyCreditsRemaining: 5000}));
    await assertFails(setDoc(refs.legacyLedger, {type: 'dailyGrant', delta: 5000}));
    await assertFails(setDoc(
      doc(db, `users/${ownerId}/billing/credits/ledger/usage-entry`),
      {type: 'usage', delta: -1},
    ));
  }

  await seedAllowanceDocs();
  assert.equal((await assertSucceeds(getDoc(ownerRefs.credits))).exists(), true);
  assert.equal((await assertSucceeds(getDoc(ownerRefs.legacyLedger))).exists(), true);
  await assertSucceeds(getDocs(collection(ownerDb, `users/${ownerId}/billing/credits/ledger`)));
  await assertSucceeds(getDoc(allowanceRefs(actors[1]).credits));
  await assertFails(getDoc(allowanceRefs(actors[2]).credits));
  await assertFails(getDoc(allowanceRefs(actors[3]).legacyLedger));

  for (const db of actors) {
    const refs = allowanceRefs(db);
    await assertFails(updateDoc(refs.credits, {dailyCreditsRemaining: 4}));
    await assertFails(deleteDoc(refs.credits));
    await assertFails(updateDoc(refs.legacyLedger, {delta: -2}));
    await assertFails(deleteDoc(refs.legacyLedger));
  }
});

test('server-owned allowance day, request, and result documents deny all client access', async () => {
  await seedAllowanceDocs();
  const actors = [
    firestoreFor(ownerId),
    firestoreFor(ownerId, anonymousClaims),
    firestoreFor(otherUserId),
    environment.unauthenticatedContext().firestore(),
  ];

  for (const db of actors) {
    const refs = allowanceRefs(db);
    await assertFails(setDoc(
      doc(db, `users/${ownerId}/saathi_allowance_days/2026-10-07`),
      {
        limit: 2000, remaining: 2000,
        testingGrant: {
          ownerUid: ownerId, dayKey: '2026-10-07',
          grantId: 'testing-forged-client', credits: 1950,
          issuedAtMillis: Date.parse('2026-10-07T12:00:00Z'),
          expiresAtMillis: Date.parse('2026-10-08T00:00:00Z'),
        },
      },
    ));
    await assertFails(setDoc(
      doc(db, `users/${ownerId}/saathi_requests/new-request`),
      {status: 'forged'},
    ));
    await assertFails(setDoc(
      doc(db, `users/${ownerId}/saathi_request_results/new-request`),
      {result: {text: 'forged'}},
    ));
    for (const ref of [refs.day, refs.request, refs.result]) {
      await assertFails(getDoc(ref));
      await assertFails(setDoc(ref, {status: 'forged'}));
      await assertFails(updateDoc(ref, {status: 'forged'}));
      await assertFails(deleteDoc(ref));
    }
    await assertFails(getDocs(collection(db, `users/${ownerId}/saathi_allowance_days`)));
    await assertFails(getDocs(collection(db, `users/${ownerId}/saathi_requests`)));
    await assertFails(getDocs(collection(db, `users/${ownerId}/saathi_request_results`)));
  }
});

test('permanent grant receipts are owner-readable, immutable and deletion-fenced', async () => {
  const receiptPath = `users/${ownerId}/saathi_credit_grants/receipt`;
  const walletPath = `users/${ownerId}/saathi_wallet/balance`;
  await environment.withSecurityRulesDisabled(async context => {
    await setDoc(doc(context.firestore(), receiptPath), {credits: 17, createdAt: new Date()});
    await setDoc(doc(context.firestore(), walletPath), {granted: 17});
  });
  const ownerDb = firestoreFor(ownerId);
  await assertSucceeds(getDoc(doc(ownerDb, receiptPath)));
  for (const count of [1, 50]) {
    await assertSucceeds(getDocs(query(collection(ownerDb, `users/${ownerId}/saathi_credit_grants`), orderBy('createdAt', 'desc'), limit(count))));
  }
  const others = [firestoreFor(otherUserId), firestoreFor(ownerId, anonymousClaims), environment.unauthenticatedContext().firestore()];
  for (const db of others) {
    await assertFails(getDoc(doc(db, receiptPath)));
    await assertFails(getDocs(collection(db, `users/${ownerId}/saathi_credit_grants`)));
  }
  for (const db of [ownerDb, ...others]) {
    await assertFails(setDoc(doc(db, receiptPath+'-new'), {credits: 999}));
    await assertFails(updateDoc(doc(db, receiptPath), {credits: 999}));
    await assertFails(deleteDoc(doc(db, receiptPath)));
    await assertFails(getDoc(doc(db, walletPath)));
    await assertFails(setDoc(doc(db, walletPath), {granted: 999}));
  }
  await environment.withSecurityRulesDisabled(async context => {
    await setDoc(doc(context.firestore(), `account_deletions/${ownerId}`), {status: 'requested'});
  });
  await assertFails(getDoc(doc(ownerDb, receiptPath)));
});

test('server usage ledger is owner-readable and client-write-denied', async () => {
  const ownerDb = firestoreFor(ownerId);
  const actors = [
    ownerDb,
    firestoreFor(ownerId, anonymousClaims),
    firestoreFor(otherUserId),
    environment.unauthenticatedContext().firestore(),
  ];
  for (const db of actors) {
    await assertFails(setDoc(
      doc(db, `users/${ownerId}/saathi_usage_ledger/new-request`),
      {type: 'usage', delta: -1},
    ));
  }

  await seedAllowanceDocs();
  const ownerRef = allowanceRefs(ownerDb).usageLedger;
  assert.equal((await assertSucceeds(getDoc(ownerRef))).exists(), true);
  await assertSucceeds(getDocs(collection(ownerDb, `users/${ownerId}/saathi_usage_ledger`)));
  await assertSucceeds(getDoc(allowanceRefs(actors[1]).usageLedger));
  await assertFails(getDoc(allowanceRefs(actors[2]).usageLedger));
  await assertFails(getDoc(allowanceRefs(actors[3]).usageLedger));

  for (const db of actors) {
    const ref = allowanceRefs(db).usageLedger;
    await assertFails(updateDoc(ref, {delta: -2}));
    await assertFails(deleteDoc(ref));
  }
});

test('owner can join, change email, leave, and rejoin the Saathi waitlist', async () => {
  const db = firestoreFor(ownerId);
  const ref = waitlistRef(db);

  await assertSucceeds(setDoc(ref, waitlist()));
  const created = await assertSucceeds(getDoc(ref));
  assert.equal(created.data().active, true);
  assert.equal(created.data().emailConsent, true);

  await assertSucceeds(updateDoc(ref, {
    email: 'alternate@example.org',
    updatedAt: serverTimestamp(),
  }));
  await assertSucceeds(updateDoc(ref, {
    active: false,
    emailConsent: false,
    updatedAt: serverTimestamp(),
  }));
  await assertSucceeds(updateDoc(ref, {
    active: true,
    emailConsent: true,
    source: 'allowance_exhausted',
    updatedAt: serverTimestamp(),
  }));
  assert.equal((await getDoc(ref)).data().email, 'alternate@example.org');
  await assertFails(getDocs(collection(
    db, `users/${ownerId}/saathi_subscription_interest`,
  )));
});

test('waitlist denies anonymous, unauthenticated, and cross-user access', async () => {
  const ownerDb = firestoreFor(ownerId);
  await assertSucceeds(setDoc(waitlistRef(ownerDb), waitlist()));

  const actors = [
    firestoreFor(ownerId, anonymousClaims),
    firestoreFor(otherUserId),
    environment.unauthenticatedContext().firestore(),
  ];
  for (const db of actors) {
    await assertFails(getDoc(waitlistRef(db)));
    await assertFails(setDoc(waitlistRef(db), waitlist()));
    await assertFails(updateDoc(waitlistRef(db), {
      email: 'attacker@example.com',
      updatedAt: serverTimestamp(),
    }));
  }
});

test('waitlist rejects malformed, forged, inactive-create, and extra fields', async () => {
  const db = firestoreFor(ownerId);
  const ref = waitlistRef(db);

  await assertFails(setDoc(ref, waitlist({email: 'not-an-email'})));
  await assertFails(setDoc(ref, waitlist({userId: otherUserId})));
  await assertFails(setDoc(ref, waitlist({source: 'marketing'})));
  await assertFails(setDoc(ref, waitlist({active: false, emailConsent: false})));
  await assertFails(setDoc(ref, waitlist({admin: true})));
  await assertFails(setDoc(waitlistRef(db, ownerId, 'second'), waitlist()));

  await assertSucceeds(setDoc(ref, waitlist()));
  await assertFails(updateDoc(ref, {emailConsent: false,
    updatedAt: serverTimestamp()}));
  await assertFails(updateDoc(ref, {createdAt: serverTimestamp(),
    updatedAt: serverTimestamp()}));
  await assertFails(deleteDoc(ref));
});

test('retired client server-time probe is denied after UTC server cutover', async () => {
  const ref = doc(firestoreFor(ownerId), '_server_time/client-probe');
  await assertFails(setDoc(ref, {requestedAt: new Date().toISOString()}));
  await assertFails(getDoc(ref));
});

test('managed ledger requires one atomic account/transaction/immutable receipt write', async () => {
  const db = firestoreFor(ownerId);
  await seedAccount();
  await environment.withSecurityRulesDisabled(async context => {
    await setDoc(doc(context.firestore(), `users/${ownerId}/savings_goals/${goalUuid}`),
      goal({goalMode:'oneTime'}));
  });
  const op = '77777777-7777-4777-8777-777777777777';
  const next = account({currentBalance:13000, ledgerProtocolVersion:1,
    ledgerOperationId:op, syncGeneration:accountUuid});
  const tx = transaction({ledgerProtocolVersion:1, ledgerOperationId:op});
  const {ledgerProtocolVersion, ledgerOperationId, ...afterTransaction} = tx;
  const eventRef = doc(db, `users/${ownerId}/account_balance_events/${op}`);
  const event = {uuid:op, accountUuid, previousBalance:12000, newBalance:13000,
    financialOperationVersion:1, intent:{entity:'ledgerOperation', version:1,
      operationId:op, userId:ownerId, uuid:accountUuid, afterTransaction}};
  await assertFails(setDoc(accountRef(db), next));
  await assertFails(setDoc(eventRef, event));
  const batch = writeBatch(db);
  batch.set(accountRef(db), next);
  batch.set(transactionRef(db), tx);
  batch.set(eventRef, event);
  await assertSucceeds(batch.commit());
  assert.equal((await getDoc(accountRef(db))).data().currentBalance, 13000);
  await assertFails(updateDoc(accountRef(db), {currentBalance:12000}));
  await assertFails(setDoc(accountRef(db), account({currentBalance:12000})));
  await assertFails(updateDoc(eventRef, {newBalance:14000}));
  await assertFails(updateDoc(transactionRef(db), {amount:2000}));
  await assertFails(deleteDoc(transactionRef(db)));
  await assertFails(setDoc(transactionRef(db, secondTransactionUuid),
    transaction({uuid:secondTransactionUuid})));
  await assertSucceeds(updateDoc(accountRef(db), {name:'Renamed'}));
  await assertFails(getDoc(doc(firestoreFor(otherUserId),
    `users/${ownerId}/account_balance_events/${op}`)));
});

test('production resolver and real Firestore transactions merge concurrent credits exactly once', async () => {
  const db = firestoreFor(ownerId);
  const baseline = account({currentBalance:2100.25,
    created_at:'2026-10-20T00:00:00.000Z', updated_at:'2026-10-20T00:00:00.000Z'});
  await seedAccount(ownerId, baseline);
  await seedParent(goal({goalMode:'oneTime'}));
  const makeIntent = (id, txUuid, amount) => ({entity:'ledgerOperation',version:1,
    operationId:id,userId:ownerId,uuid:accountUuid,accountBefore:baseline,
    accountAfter:{...baseline,currentBalance:2100.25+amount,
      updated_at:'2026-10-20T00:01:00.000Z'},beforeTransaction:null,
    afterTransaction:transaction({uuid:txUuid,amount,schemaVersion:4,
      date:'2026-10-20T00:00:00.000Z', created_at:'2026-10-20T00:00:00.000Z',
      updated_at:'2026-10-20T00:01:00.000Z'})});
  const intents = [makeIntent('77777777-7777-4777-8777-777777777777', transactionUuid, 2),
    makeIntent('88888888-8888-4888-8888-888888888888', secondTransactionUuid, 3)];
  const applyOnce = (intent, observed) => runTransaction(db, async cloud => {
    const eventRef = doc(db, `users/${ownerId}/account_balance_events/${intent.operationId}`);
    const txRef = transactionRef(db, intent.afterTransaction.uuid);
    const event = await cloud.get(eventRef);
    const current = await cloud.get(accountRef(db));
    observed.account = current.data();
    const tx = await cloud.get(txRef);
    const resolved = spawnSync('dart', [resolve('../tool/financial_sync_probe.dart')], {
      input:JSON.stringify({intent,ownerUid:ownerId,remoteAccount:current.data(),
        remoteTransaction:tx.exists()?tx.data():null,
        existingEvent:event.exists()?event.data():null}), encoding:'utf8'});
    assert.equal(resolved.status,0,resolved.stderr);
    const result = JSON.parse(resolved.stdout);
    if (!result.alreadyApplied) {
      cloud.set(accountRef(db), result.account);
      cloud.set(txRef, result.transaction);
      cloud.set(eventRef, result.event);
    }
  });
  const apply = async intent => {
    for (let attempt=0; attempt<5; attempt++) {
      const observed = {};
      try {return await applyOnce(intent, observed);}
      catch(error) {
        if (error.code !== 'permission-denied' || attempt === 4) throw error;
        const current = await getDoc(accountRef(db));
        const event = await getDoc(doc(db,
          `users/${ownerId}/account_balance_events/${intent.operationId}`));
        if (JSON.stringify(current.data()) === JSON.stringify(observed.account) && !event.exists()) {
          throw error;
        }
      }
    }
  };
  await Promise.all(intents.map(apply));
  assert.equal((await getDoc(accountRef(db))).data().currentBalance,2105.25);
  for (const intent of intents) await apply(intent);
  assert.equal((await getDoc(accountRef(db))).data().currentBalance,2105.25);
  assert.equal((await getDoc(transactionRef(db))).data().amount,2);
  assert.equal((await getDoc(transactionRef(db,secondTransactionUuid))).data().amount,3);
  const reused = {...intents[0],accountAfter:{...baseline,currentBalance:2104.25},
    afterTransaction:{...intents[0].afterTransaction,amount:4}};
  await assert.rejects(apply(reused));
  assert.equal((await getDoc(accountRef(db))).data().currentBalance,2105.25);
});

test('initial account ledger is frozen until bootstrap completion and older writes cannot bypass it', async () => {
  const db = firestoreFor(ownerId);
  const id = '99999999-9999-4999-8999-999999999999';
  await seedAccount(ownerId, account({ledgerBootstrapId:id, ledgerBootstrapPending:true}));
  await seedParent(goal({goalMode:'oneTime'}));
  await assertFails(updateDoc(accountRef(db), {currentBalance:13000}));
  await assertFails(setDoc(transactionRef(db), transaction()));
  await assertSucceeds(setDoc(transactionRef(db), transaction({ledgerBootstrapId:id})));
  await assertFails(updateDoc(accountRef(db), {ledgerBootstrapPending:false}));
  await assertSucceeds(updateDoc(accountRef(db), {ledgerBootstrapPending:false,
    ledgerProtocolVersion:1,ledgerOperationId:id,syncGeneration:accountUuid}));
  await assertFails(updateDoc(accountRef(db), {currentBalance:13000}));
  await assertFails(deleteDoc(transactionRef(db)));
  await assertFails(setDoc(transactionRef(db,secondTransactionUuid),
    transaction({uuid:secondTransactionUuid,ledgerBootstrapId:id})));
});
