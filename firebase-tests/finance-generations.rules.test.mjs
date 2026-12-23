import assert from 'node:assert/strict';
import {after, before, beforeEach, test} from 'node:test';
import {readFile} from 'node:fs/promises';
import {assertFails, assertSucceeds, initializeTestEnvironment} from '@firebase/rules-unit-testing';
import {collection, deleteDoc, doc, getDoc, getDocs, setDoc, updateDoc, writeBatch} from 'firebase/firestore';

const owner = 'restore-owner';
const generation = '11111111-1111-4111-8111-111111111111';
const nextGeneration = '22222222-2222-4222-8222-222222222222';
const goalId = '33333333-3333-4333-8333-333333333333';
const accountId = '44444444-4444-4444-8444-444444444444';
const transactionId = '55555555-5555-4555-8555-555555555555';
const eventId = '66666666-6666-4666-8666-666666666666';
const occurrenceId = '77777777-7777-4777-8777-777777777777';
const hash = 'a'.repeat(64);
const time = '2026-10-20T00:00:00.000Z';
const claims = {firebase: {sign_in_provider: 'password'}};
const counts = {savings_goals: 1, accounts: 1, transactions: 1,
  goal_occurrences: 0, account_balance_events: 1};
let environment;
let db;
const stateRef = (client = db) => doc(client, `users/${owner}/finance_state/current`);
const manifestRef = (id = generation, client = db) =>
  doc(client, `users/${owner}/finance_generations/${id}`);
const root = id => id === 'legacy' ? `users/${owner}` :
  `users/${owner}/finance_generations/${id}`;
const ref = (name, id, epoch = generation, client = db) =>
  doc(client, `${root(epoch)}/${name}/${id}`);
const goal = (extra = {}) => ({uuid: goalId, title: 'Restore goal',
  targetAmount: 1000, goalMode: 'oneTime', completed: false, ...extra});
const account = (extra = {}) => ({uuid: accountId, name: 'Savings',
  currentBalance: 100, syncGeneration: generation, archived: false, deletedAt: null, ...extra});
const transaction = (extra = {}) => ({uuid: transactionId, accountUuid: accountId,
  goalUuid: goalId, amount: 10, transactionType: 'credit', deletedAt: null, ...extra});
const event = (extra = {}) => ({uuid: eventId, accountUuid: accountId,
  previousBalance: 90, newBalance: 100, ...extra});
const manifest = (previous = 'legacy', extra = {}) => ({version: 1,
  ownerUid: owner, previousGeneration: previous, snapshotHash: hash,
  state: 'staging', counts, createdAt: time, ...extra});
const ready = (active = 'legacy') => ({version: 1, activeGeneration: active,
  stagingGeneration: null, phase: 'ready', restoreHash: null});
const staging = (id = generation, previous = 'legacy') => ({version: 1,
  activeGeneration: previous, stagingGeneration: id, phase: 'staging', restoreHash: hash});

async function beginStage(id = generation, previous = 'legacy', extra = {}) {
  const batch = writeBatch(db);
  batch.set(stateRef(), staging(id, previous));
  batch.set(manifestRef(id), manifest(previous, extra));
  await batch.commit();
}
async function seedStage() {
  await setDoc(ref('savings_goals', goalId), goal());
  await setDoc(ref('accounts', accountId), account({syncGeneration: generation}));
  await setDoc(ref('transactions', transactionId), transaction());
  await setDoc(ref('account_balance_events', eventId), event());
}
async function seal(id = generation) {
  await updateDoc(manifestRef(id), {state: 'sealed'});
}
async function publish(id = generation) {
  await setDoc(stateRef(), ready(id));
}

before(async () => {
  environment = await initializeTestEnvironment({
    projectId: 'demo-goalx-generations',
    firestore: {rules: await readFile(new URL('../firestore.rules', import.meta.url), 'utf8')},
  });
});
beforeEach(async () => {
  await environment.clearFirestore();
  db = environment.authenticatedContext(owner, claims).firestore();
});
after(async () => { await environment.cleanup(); });

test('legacy no-control writes still work; staging locks every live finance collection', async () => {
  await assertSucceeds(setDoc(ref('savings_goals', goalId, 'legacy'), goal()));
  await assertSucceeds(setDoc(ref('accounts', accountId, 'legacy'), account()));
  await assertSucceeds(setDoc(ref('transactions', transactionId, 'legacy'), transaction()));
  await assertSucceeds(setDoc(ref('account_balance_events', eventId, 'legacy'), event()));
  await beginStage();
  for (const [name, id, data] of [
    ['savings_goals', goalId, goal()], ['accounts', accountId, account()],
    ['transactions', transactionId, transaction()],
    ['account_balance_events', eventId, event()],
  ]) {
    await assertSucceeds(getDoc(ref(name, id, 'legacy')));
    await assertFails(setDoc(ref(name, id, 'legacy'), data));
  }
  await assertFails(setDoc(ref('goal_occurrences', occurrenceId, 'legacy'), {}));
});

test('control cannot directly select an arbitrary generation, omit its manifest, or be deleted', async () => {
  await assertFails(setDoc(stateRef(), ready(generation)));
  await assertFails(setDoc(stateRef(), staging()));
  await assertSucceeds(setDoc(stateRef(), ready()));
  await assertFails(updateDoc(stateRef(), {activeGeneration: generation}));
  await assertFails(deleteDoc(stateRef()));
  await assertFails(setDoc(doc(db, `users/${owner}/finance_state/other`), ready()));
});

test('cross-owner and anonymous callers cannot stage, publish, or inspect the restore', async () => {
  await beginStage();
  for (const client of [
    environment.authenticatedContext('another-owner', claims).firestore(),
    environment.authenticatedContext(owner, {firebase: {sign_in_provider: 'anonymous'}}).firestore(),
  ]) {
    await assertFails(setDoc(stateRef(client), ready(generation)));
    await assertFails(setDoc(ref('accounts', accountId, generation, client), account()));
  }
  const other = environment.authenticatedContext('another-owner', claims).firestore();
  await assertFails(getDoc(manifestRef(generation, other)));
  await assertFails(getDoc(stateRef(other)));
});

test('malformed owner, counts, hash and manifest identity are rejected', async () => {
  for (const extra of [
    {ownerUid: 'another-owner'}, {counts: {...counts, accounts: -1}},
    {counts: {accounts: 1}}, {snapshotHash: 'bad'}, {state: 'sealed'},
    {createdAt: 'not-a-date'}, {unexpected: true},
  ]) {
    await assertFails(beginStage(generation, 'legacy', extra));
  }
  await assertSucceeds(beginStage());
  await assertFails(updateDoc(manifestRef(), {snapshotHash: 'b'.repeat(64)}));
  await assertFails(updateDoc(manifestRef(), {counts: {...counts, accounts: 2}}));
});

test('staged copies are exact immutable retries and cannot use a flat parent', async () => {
  await setDoc(ref('savings_goals', goalId, 'legacy'), goal());
  await setDoc(ref('accounts', accountId, 'legacy'), account());
  await beginStage();
  await assertFails(setDoc(ref('transactions', transactionId), transaction()));
  await assertFails(setDoc(ref('accounts', accountId), account({syncGeneration: accountId})));
  await seedStage();
  for (const [name, id, data] of [
    ['savings_goals', goalId, goal()],
    ['accounts', accountId, account({syncGeneration: generation})],
    ['transactions', transactionId, transaction()],
    ['account_balance_events', eventId, event()],
  ]) {
    await assertSucceeds(setDoc(ref(name, id), data));
    await assertFails(updateDoc(ref(name, id), {changed: true}));
    await assertFails(deleteDoc(ref(name, id)));
  }
  await assertFails(setDoc(ref('unknown_collection', goalId), {uuid: goalId}));
});

test('closed recurring history can be staged without reopening its parent', async () => {
  await beginStage();
  await setDoc(ref('savings_goals', goalId), goal({
    completed: true, goalMode: 'recurringContribution', cycleTargetAmount: 10,
    recurrenceFrequency: 'monthly', recurrenceInterval: 1,
    recurrenceAnchorDate: time, recurrenceEndType: 'ongoing', fundingFrequency: 'manual',
    carryForward: false, remindersMuted: false, scheduleVersion: 1,
  }));
  await setDoc(ref('accounts', accountId), account());
  const occurrence = {uuid: occurrenceId, goalUuid: goalId, cycleKey: 'v1:2026-10-20',
    windowStart: time, dueDate: time, targetAmount: 10, status: 'fulfilled',
    fulfilledAmount: 10, fulfilledAt: time, scheduleVersion: 1, createdAt: time, updatedAt: time};
  await assertSucceeds(setDoc(ref('goal_occurrences', occurrenceId), occurrence));
  await assertSucceeds(setDoc(ref('transactions', transactionId),
    transaction({goalOccurrenceKey: occurrenceId})));
  await seal();
  await publish();
  await assertFails(updateDoc(ref('goal_occurrences', occurrenceId), {updatedAt: time}));
});

test('publication requires sealing; sealed records and metadata cannot change', async () => {
  await beginStage();
  await seedStage();
  await assertFails(publish());
  await seal();
  await assertSucceeds(getDoc(ref('accounts', accountId)));
  await assertFails(updateDoc(ref('accounts', accountId), {currentBalance: 200}));
  await assertFails(setDoc(ref('accounts', nextGeneration), account({uuid: nextGeneration})));
  await assertFails(updateDoc(manifestRef(), {state: 'staging'}));
  await assertFails(updateDoc(manifestRef(), {snapshotHash: 'b'.repeat(64)}));
  await assertSucceeds(publish());
  await assertFails(deleteDoc(manifestRef()));
});

test('cutover blocks legacy writes and reads while active generation is usable', async () => {
  await setDoc(ref('accounts', accountId, 'legacy'), account());
  await beginStage(); await seedStage(); await seal(); await publish();
  await assertFails(getDoc(ref('accounts', accountId, 'legacy')));
  await assertFails(setDoc(ref('accounts', accountId, 'legacy'), account()));
  await assertSucceeds(getDoc(ref('accounts', accountId)));
  await assertSucceeds(updateDoc(ref('accounts', accountId), {name: 'Updated savings'}));
  await assertFails(setDoc(stateRef(), ready()));
  await assertFails(setDoc(stateRef(), ready(nextGeneration)));
});

test('explicit cancellation preserves the active dataset and abandons staging writes', async () => {
  await setDoc(ref('accounts', accountId, 'legacy'), account());
  await beginStage(); await seedStage();
  await assertSucceeds(setDoc(stateRef(), ready()));
  await assertSucceeds(updateDoc(ref('accounts', accountId, 'legacy'), {name: 'Still live'}));
  await assertFails(updateDoc(ref('accounts', accountId), {name: 'Abandoned'}));
  await assertFails(publish());
  assert.equal((await getDoc(ref('accounts', accountId, 'legacy'))).data().currentBalance, 100);
});

test('retired generations cannot be modified after a second restore', async () => {
  await beginStage(); await seedStage(); await seal(); await publish();
  await beginStage(nextGeneration, generation);
  await assertFails(updateDoc(ref('accounts', accountId), {name: 'Concurrent old edit'}));
  await setDoc(ref('accounts', accountId, nextGeneration),
    account({currentBalance: 150, syncGeneration: nextGeneration}));
  await seal(nextGeneration); await publish(nextGeneration);
  await assertFails(updateDoc(ref('accounts', accountId), {currentBalance: 200}));
  await assertFails(setDoc(stateRef(), ready(generation)));
  assert.equal((await getDoc(ref('accounts', accountId, nextGeneration))).data().currentBalance, 150);
});

test('copied receipts remain immutable provenance and cannot authorize a fresh active effect', async () => {
  await beginStage();
  await setDoc(ref('accounts', accountId), account({ledgerProtocolVersion: 1,
    ledgerOperationId: eventId, syncGeneration: generation}));
  const historical = event({financialOperationVersion: 1,
    intent: {entity: 'ledgerOperation', version: 1, operationId: eventId, userId: owner, uuid: accountId}});
  await assertSucceeds(setDoc(ref('account_balance_events', eventId), historical));
  await seal(); await publish();
  await assertSucceeds(setDoc(ref('account_balance_events', eventId), historical));
  await assertFails(updateDoc(ref('account_balance_events', eventId), {newBalance: 500}));
  await assertFails(updateDoc(ref('accounts', accountId), {currentBalance: 500}));
  await assertFails(setDoc(ref('account_balance_events', nextGeneration),
    event({uuid: nextGeneration, financialOperationVersion: 1,
      intent: {entity: 'ledgerOperation', version: 1, operationId: nextGeneration, userId: owner, uuid: accountId}})));
});

test('active-generation account, transaction and new receipt still commit atomically', async () => {
  await beginStage(); await seedStage(); await seal(); await publish();
  const op = nextGeneration;
  const after = transaction({amount: 20});
  const nextAccount = account({currentBalance: 120, syncGeneration: generation,
    ledgerProtocolVersion: 1, ledgerOperationId: op});
  const nextTransaction = {...after, ledgerProtocolVersion: 1, ledgerOperationId: op};
  const receipt = event({uuid: op, previousBalance: 100, newBalance: 120,
    financialOperationVersion: 1, intent: {entity: 'ledgerOperation', version: 1,
      operationId: op, userId: owner, uuid: accountId, afterTransaction: after}});
  await assertFails(setDoc(ref('accounts', accountId), nextAccount));
  const batch = writeBatch(db);
  batch.set(ref('accounts', accountId), nextAccount);
  batch.set(ref('transactions', transactionId), nextTransaction);
  batch.set(ref('account_balance_events', op), receipt);
  await assertSucceeds(batch.commit());
  assert.equal((await getDoc(ref('accounts', accountId))).data().currentBalance, 120);
  await assertFails(updateDoc(ref('transactions', transactionId), {amount: 30}));
});

test('more than 500 immutable staged documents publish across multiple commits', async () => {
  await beginStage(generation, 'legacy', {counts: {...counts, savings_goals: 501,
    accounts: 0, transactions: 0, account_balance_events: 0}});
  for (let start = 0; start < 501; start += 200) {
    const batch = writeBatch(db);
    for (let i = start; i < Math.min(start + 200, 501); i++) {
      const id = `aaaaaaaa-aaaa-4aaa-8aaa-${String(i).padStart(12, '0')}`;
      batch.set(ref('savings_goals', id), goal({uuid: id}));
    }
    await assertSucceeds(batch.commit());
  }
  await seal();
  // Full aggregate completeness is checked by the client, not inferred by rules.
  assert.equal((await getDocs(collection(db, `${root(generation)}/savings_goals`))).size, 501);
  await publish();
  assert.equal((await getDocs(collection(db, `${root(generation)}/savings_goals`))).size, 501);
});
