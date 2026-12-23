# GoalX architecture

GoalX is a local-first Flutter application with optional owner-scoped Firebase
sync and AI guidance.

## Runtime layers

| Layer | Responsibility |
|---|---|
| Screens and widgets | Responsive UI, semantics, review surfaces, and navigation |
| GetX controllers | Loaded application state and user-flow orchestration |
| Domain services | Ledger math, recurring schedules, Goal Pulse, sync, backup, notifications, and AI action validation |
| Hive and GetStorage | Local finance records, conversation context, and preferences |
| Firebase Auth and Firestore | Identity, optional cloud sync, conversations, and AI allowance records |
| Firebase App Check and AI Logic | Attested access to Gemini without a client-side provider secret |

## Core records

- `SavingsGoal`: goal identity, target, recurrence, status, and planning metadata.
- `GoalOccurrence`: deterministic status for one recurring cycle.
- `Account`: a manually tracked source of funds.
- `AccountTransaction`: the UUID relationship between an account and goal.
- `AccountBalanceEvent`: audit record for manual account-balance edits.
- `UserProfile` and conversation models: identity and Saathi context.

Hive integer keys are local implementation details. UUIDs are the relationship
keys used across local storage, Firestore, backup, restore, and AI actions.

## Ledger contract

```text
saved contribution: goal progress + amount, source account - amount
withdrawal:         goal progress - amount, source account + amount
```

Create, edit, and delete operations use the ledger service so the old effect is
reversed exactly once. Goal progress is derived from transactions; recurring
status and Goal Pulse metadata never move money.

## Persistence and sync

Core finance records are written locally first. Signed-in, non-anonymous users
can sync UUID-addressed records through their own Firestore tree. A durable
outbox records pending mutations. Conflict resolution currently uses record
timestamps, so offline multi-device conflict handling remains an area for
hardening.

Backups are versioned JSON. Restore validates identity and relationships before
replacing finance data and attempts rollback when persistence fails.

## AI trust boundary

Saathi sends a bounded context snapshot through Firebase AI Logic. App Check
and Firebase Authentication protect the service boundary. Model output is
untrusted:

- raw model HTML is not rendered;
- plan HTML is validated and sandboxed;
- sensitive identifiers are rejected before model persistence;
- entity selection must be deterministic;
- every proposed financial record is shown for review;
- normal domain validation performs the final mutation.

The daily AI allowance is client-coordinated Firestore state. It is a product
usage control, not a billing-grade or tamper-resistant entitlement.

## Product boundaries

GoalX:

- records money manually;
- does not connect to banks or payment rails;
- does not move money;
- does not provide regulated investment advice;
- does not treat AI output as automatic authority.
