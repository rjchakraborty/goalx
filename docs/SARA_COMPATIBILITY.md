# App and Sara compatibility gate

## v1.1.0 Ritual & Clarity release (on-device Sara + 4-tab shell)

- **4-Tab Navigation & Profile Settings (`HomeScreen`, `ProfileHeader`, `SettingsScreen`, `PlanScreen`)**: Replaced the bottom-bar `Settings` tab with `Plan` (`Dashboard` · `Plan` · `Sara` · `Accounts`), and moved `SettingsScreen(showAppBar: true)` under the top-right `ProfileHeader` action (`key: profile-open-settings`). Added `SaraHomeDestination.plan` while preserving the frozen v1 `SaraAppDestination` tool schema enum (routing `"open plan"` / `"open payday split"` via `args['homeDestination'] == 'plan'` in `SaraProgrammaticToolRouter` and `GeminiChatService`), and kept `SaraAppDestination.settings` routable from Sara via `HomeScreen`'s `SaraHomeNavigation` handler.
- **Payday Split Ritual & Atomic Batch Ledger (`PaydaySplitService`, `PaydaySplitScreen`, `LedgerService.recordBatch`)**: Added deterministic priority allocation (upcoming `recurringObligation` cycles -> `GoalPulseService` commitments -> active goals) and `LedgerService.recordBatch` which pre-validates every item cumulatively (balances and recurring cycles) before writing each item through the existing crash-safe journal and `SyncOutboxService`.
- **60-Second Guided Setup & Proactive Dashboard (`GuidedSetupScreen`, `DashboardInsightService`, `DashboardInsightStrip`)**: Added skippable onboarding (currency, payday date, optional income/expense baselines, starter goals, first account) plus max-2 deterministic Dashboard insight cards (Over-Allocated Cash, Payday Ready, Upcoming Obligation, Emergency Runway, Account Maturity) using local baselines and `SaraFinanceCalculators.calculateEmergencyFund`.
- **Allocated vs Free Cash Guard & Quick-Log Chips (`AccountAllocationService`, `AccountsScreen`, `GoalDetailsScreen`)**: Added exact `LedgerMath`-based active-goal allocation vs free-cash breakdown per account and currency-scaled quick-log preset chips in `GoalDetailsScreen` without changing schema v4 ledger semantics.
- **Privacy-Safe Funnel Telemetry & Feature Boundaries (`FunnelTelemetryService`, `GoalXFeatureFlags`, `StorageManager`)**: Added opt-out (`analytics_opt_out`) allowlist-sanitized funnel events (zero currency amounts, goal/account names, or PII) outside `_goalPreferenceKeys`, preserving Sara preference snapshot compatibility.

## On-device Sara NLU, SQLite knowledge graph & retired credit metering

- Release `1.0.3+13` switches `AccountDeletionService` to 100% client-side Firestore/Storage/Auth deletion (zero Cloud Functions), removes `backend/saathi_allowance/` and the `functions` block from `firebase.json` (preserving shared schema/action test fixtures under `test/fixtures/`), and removes the legacy `gateway` feature mapping from `sara_feature_compatibility.json`.
- Replaced cloud `firebase_ai` / `saathiProxy` chat inference, cloud embeddings (`users/{uid}/conversation_embeddings`), and paid AI credit blocking with a local-first on-device Sara runtime (`SaraOnDeviceEngine`, SQLite FTS5 + INT8 cosine vector + graph traversal knowledge base, offline 6-calculator finance suite, deterministic tool router with `local_slot_turns` persistence and `SaraToolSession` reviewed `sr_...` binding, and local conversation summarization/indexing).
- Added a standalone Web-safe pure in-memory fallback (`SaraKbDatabase.pureInMemory()` + `decodeGzipBytes`) so unit/widget checks and Flutter Web builds compile and operate without requiring native FFI SQLite bindings at boot.
- Switched chatbot eligibility (`ChatbotAccessPolicy`, `SaathiEligibilityService`, `AiChatbotController`, `HomeScreen`, `AnswerSuggestionService`, `ConversationInsightsService`, `CreditController`, `CreditIndicator`, `SettingsScreen`, `PremiumAuthGateSheet`, and `BackupRestoreManager`) to local-first execution with zero startup cloud allowance fetches and sanitized local conversation backup/restore.
- Persisted on-device sync preferences (`wifi_only_model_download`, `last_etag`, `last_checked_at`) and added optional Ed25519 manifest/model signature verification in `SaraKbSyncManager`.
- Integrated `flutter_onnxruntime` (`SaraOnnxNluRuntime`) with pure-Dart WordPiece tokenizer parity (`goalx-sara-nlu-v1` English-only dual-head NLU), `encoder_version` KB vector space isolation, `calculateFireCorpus` FIRE calculator, `connectivity_plus` Wi-Fi detection, atomic model zip staging within the 120 MB extracted cap, and Android ProGuard keep rules (`android/app/proguard-rules.pro`).
- Updated privacy and status UI: `SaathiAdultDialog` removes legacy Google Gemini sharing copy; `BillingScreen` triggers `checkForUpdates(includeModelDownload: true)`; `OnDeviceAiStatusScreen` surfaces live download progress (`LinearProgressIndicator`, MB transfer counts, and human-readable `syncStage`), English NLU active copy, and on-device privacy card; `AIChatbotScreen` reconciles welcome trust copy and `'Create a goal'` starter chip with `maestro/50_money_guide_entry.yaml` and adds a subtle `onSurfaceVariant` footer caption without modifying `SaathiToolbarTitle`; `CreditIndicator` preserves >= 48x48 touch targets and a compact syncing indicator; `ClarificationQuestionCard` wraps `RadioListTile` options in `Material(type: MaterialType.transparency)` so rendering inside colored message bubbles throws no `FlutterError`.
- Added non-blocking `SaraOnDeviceEngine.instance.ensureInitialized()` startup hook in `lib/main.dart`, guarded `ConversationFirebaseService.updateMemorySnapshot` against missing documents, and expanded deterministic crisis/SEBI regex coverage in `SaraSafetyGate`.
- Synced `scripts/deploy_web.sh`, `scripts/run_maestro_ios.sh`, `scripts/run_maestro_android.sh`, `scripts/test_sara_compatibility.sh` (without the retired `backend/saathi_allowance` test step), helper QA scripts, and `maestro/*.yaml` on `feat/on-device-sara`, adding `test/on_device_sara/sara_onnx_runtime_test.dart`, `test/on_device_sara/sara_privacy_and_status_ui_test.dart`, and `test/on_device_sara/sara_challenger_regression_test.dart` to `sara_feature_compatibility.json`.
- Native runtime UI/simulator QA (`ios-simulator-qa`, `goalx-ios-e2e`) and optional remote CDN manifest verification remain separate validation gates after unit, widget, regression, and Web compile gates pass.

## In-app response reporting — release candidate

Each nonempty Sara reply offers Report response. The confirmation sheet shares
only that response (explicitly limited to 16,000 characters) and the user's
explanation with GoalX support. No other chat, financial write, generation or
credit charge is triggered. A server-acknowledged transaction retains one report
identity and immutable text on retry; anonymous and changed-owner sessions are
rejected. Reports live below the owner document so account erasure includes them.
Rules allow owner creation and individual receipt reads, prohibit client edits,
deletion/listing and cross-owner access, and require bounded fields/server time.
Native UI, live permission and delivery acceptance remain pending.

Unambiguous unfiltered active-account highest-balance questions may now use the
existing local read-only reply path, including an explicitly requested percentage
to two decimal places. Exact tool decimals drive rounding; zero totals and tied
leaders are explicit. Unsupported wording, filters, historical/hypothetical data
or mixed writes retain the normal provider path. The existing pending-action,
retry, owner/source and fresh-snapshot guards still apply before publication.
Saved non-English or malformed language preferences use the normal provider
path rather than receiving a hardcoded English local reply.
No AI credits are used only when this local path actually answers. Live release
b88c12df56a7e55d answers the supported comparison in128ms with zero server ledger
deductions (one warm observation). Full1096Flutter/322backend checks pass. Fresh
live diagnostic recovery preserves257records and saved messages; an earlier
missing AppCheck-exchange assertion and unavailable badge remain retained as an
unresolved intermittent observation. Physical Safari/native acceptance is separate.

Explicit active-account balance comparisons preload the existing account tool
before the first generation. Named activity reads take precedence. The journal
stores the exact active scope and original prompt for recovery, with separate
validation for empty/paginated summaries; named single-account recovery remains
compatible. This avoids one lookup generation without bypassing model, credit,
owner, revision or review checks. Real provider latency and recovery verification
for this newer candidate are separate gates. Its real Firebase/Gemini WebKit
ranking check passes in one call with six reconciled credits and unchanged
financial records; 4.514-second final response still fails the latency target.
Full1093 Flutter/322 backend checks pass. Real separate-profile WebKit cloud
recovery, reload, sign-out and relogin pass with zero generation calls,253
protected records and saved messages exact. Physical Safari/native acceptance
and publication remain separate. The two-call measurements below precede this candidate.

Account list reads include an exact full-filter balance total and highest-balance
summary from the same detached, owner-bound snapshot. Ordinary items retain their
pagination; at most five tied leaders are returned with the full tie count.
Archived/deleted/query filters, decimal arithmetic, issued references and stale
snapshot rejection remain authoritative. Targeted aggregate prompts can use this
summary without fetching every page, and must not divide by a zero total or
claim a truncated tie list is complete. Credits, round limits, models and financial
writes are unchanged. Real Firebase/Gemini WebKit candidate check passes the
15-account ranking and 80.45% calculation in two calls, with exactly 11 credits
reconciled and financial/grant records unchanged. Final response took 9.342 s:
the under-three-second latency gate fails. This candidate is not published;
native runtime and physical Safari acceptance remain separate.

Recurring goal detail refreshes acquire independent financial leases for the
summary, cycle history and next funding cycle. A transaction controller notice
can arrive inside a ledger commit; unawaited presentation work must not retain
that commit's expiring lease and deadlock subsequent queued reads. Financial
serialization, owner fencing, ledger writes and sync remain unchanged. A real
Hive/widget regression records one 50,000 deposit, verifies the 50,001 balance
and one transaction, and requires the summary to leave its loading state.
Live browser acceptance remains separate from this regression.

Answered clarification history renders its saved text as Markdown with the
existing reply typography. Current input cards and action controls stay unchanged;
no stored text, credits or provider requests change. History formatting has no
link callback. Transition and restored-message tests are separate from real
saved-history visual acceptance on the web build.

Web startup captures an allowlisted hash destination before the temporary app
can replace it. Sara (including the Saathi alias) passes through the
existing startup and settled-auth checks; unknown destinations open home.
The destination is launch-local and never persisted in user storage. Later auth
routes without an explicit return argument retain the default home destination.
Real signed-in reload, signed-out login and sign-out/relogin preservation checks
remain required before publishing; component tests do not prove browser routing.

Default Hosting publication rejects app-only output through the reviewed sibling
landing guard. Releases compose the sanitized app with the reviewed marketing
build and use the emitted Hosting config. This preserves same-origin storage and
the `/app` entry; it does not change Sara, backend, mobile or application versions.

Final sync dataset validation records only start/verified stages and elapsed time.
The existing server read remains awaited under the financial lock; no owner,
dataset, snapshot or mutation safeguards change. This isolates post-upload delay
from model latency without logging identifiers or record contents.

Pending-request recovery continues after acknowledging a server-confirmed missing
request, so an older completed paid round can resume from its saved result in the
same pass. Retry remains unavailable while status recovery runs. Owner/session,
source/snapshot checks, durable acknowledgement and financial review are unchanged.
The prior missing-request notice clears only after the current recovery pass
has reconciled every chat/final-plan request for the owner.
Real interrupted provider recovery remains required; component gating tests alone
do not prove no repeated charge or successful browser recovery.

New account activity turns may bootstrap one unambiguous complete account name
through the existing typed list reader before generation. The exact result,
opaque-reference registry and prompt persist before any paid call; recovery
retains them and older pending turns are never rebuilt. The optional private
bootstrapAccountRead field does not enter cloud memory or change financial
schemas. Goal-read protocols remain separate. Ambiguous/partial/overlapping names
keep the existing flow. Operation budgets, snapshot checks and credit enforcement
remain authoritative. Real provider filter fidelity, round count, settlement and
interrupted/reopened acceptance remain separate from deterministic tests.

Complete named-account activity reads also accept "transaction activity" and an
explicit opening-balance distinction. The local reply explains that opening
balances and balance corrections are separate from transactions; it never infers
an original opening amount from the current balance. Existing owner/snapshot,
ambiguity, paging and typed-row checks remain. Unsupported compound qualifiers
retain the provider flow. Real browser persistence and zero-charge acceptance
remain required separately from formatter regression tests.

Tool-enabled prompts mentioning account(s) or balance(s) receive a scope rule
keeping single-account answers scoped to that account; combined
totals require an explicit request. Hypothetical calculations are distinguished
from recorded balances and never authorize writes. Existing context, tools,
validators, review, persistence and credit enforcement are unchanged. Prompt
budget/safety regressions do not prove answer focus: real provider acceptance
must cover a named-account hypothetical and an explicitly requested aggregate.

Web uploads with a clean profile and empty outbox overlap profile identity
validation with collection comparison reads. Both must finish successfully before
financial upload begins; all ordered writes and transaction/dataset/owner guards
remain. Native, dirty-profile and pending-outbox paths keep serial preparation.
No reads are skipped. Real Firebase overlap, preservation and failure acceptance
are required separately from existing mapped regression checks.

Transient callable allowance-read failures get one delayed server read after five
seconds, fenced by owner generation and request epoch. New reads cancel the timer;
success resets its budget. Sign-out/disposal cancel recovery, and midnight does
not stack a second retry. Permission and malformed-response errors retain their
failure state. This never retries generation or Apply or grants credits locally.
Component retry coverage does not prove live recovery from Cloud Run capacity.

The web auth logo preserves the original 1024px alpha channel but omits unused
RGB artwork: its sole consumer applies the theme colour with BlendMode.srcIn.
Use the original PNG for untinted artwork and native rendering. Real WebKit
light/dark logo crops match exactly; package, Auth and recovery acceptance remain
required before publication. This asset change does not alter Sara contracts.

Selecting saved history commits its exact transcript and owner/conversation
binding locally but does not publish an unchanged cloud memory snapshot. This
avoids read-triggered history reordering and two unnecessary Firestore writes.
Actual reply, review, pending-message and New Chat persistence retain their
existing cloud publication paths. Local durable recovery remains mandatory
before input is enabled. Real browser no-write/recovery acceptance is separate
from the local Hive and cloud-adapter regression tests.

Credit activity labels a daily reset entry as Daily balance, because its stored
50-credit value excludes permanent extra credits. Other historical balances keep
their existing meaning and values. The subtitle identifies recent daily grants,
extra credits and AI usage. No ledger query, parser, grant, reset, deduction,
model, navigation or persistence behavior changes.

The exact basic-chat INITIAL GOAL CLARIFICATION profile now uses a provider
grammar limited to one open goal-title question, with no tools, actions or
duplicate message. Follow-ups, detailed requests and other features retain their
existing grammar. Token counting, reservations, settlement, output validation
and model fallback remain unchanged. Real provider comparisons are separate
from live callable, client and native acceptance; this candidate is unreleased.

Web startup hints preconnect only to the existing Firebase Auth and Firestore
origins. No API requests, credentials, early SDK execution or new providers are
introduced. Auth, credit, persistence and native behavior are unchanged. Actual
connection reuse and visible latency require browser measurement.

Goal progress presentation now uses the same current-download readiness as the
web empty-state sections. A complete, owner-fenced download and controller refresh
can display progress while upload continues. Failed reads still show unavailable;
edit admission, financial locks, sign-out and Sara review retain full sync gating.
Native readiness is unchanged. Runtime timing and cross-owner recovery acceptance
remain separate from isolated presentation regression coverage.

Goal editor name, target amount and date now expose their visible labels on the
input semantics. The separate visual captions are excluded from semantics to
avoid duplicate announcements. Parsing, validation, navigation and persistence
are unchanged. Regression checks labels alongside failed-save preservation;
browser role/label checks and native screen-reader acceptance remain separate.

Reviewed local-commit actions now retain the financial lease through durable
receipt projection, preventing a detached uploader from delaying Applied UI.
Server verification stays before admission; cloud acknowledgment stays detached
or outside the lease. Legacy create acknowledgment is unchanged. Nested store
admission, owner/dataset fencing and committed proof remain authoritative.
Real-Hive ordering is regression coverage, not cloud or device acceptance.

Reviewed Apply diagnostics record only fixed stages and elapsed time around
server-message verification, batch execution, local projection and acknowledgment.
No payload, identity or financial values are logged; mutation order, ownership,
credit rules and recovery behavior are unchanged. Feedback-ready means the
controller can return, not that a browser frame has painted. Real visible timing
must be measured separately before attributing or claiming a latency improvement.

Portable goal proposal candidate: new goal-edit messages carry a versioned
owner/conversation/message/action binding, target UUID, review time and hashes
of the original context/state/outcome. No Hive IDs, execution receipts, committed
status or outbox operations are transferred. The original frozen local plan is
the export source. Server-message verification now binds the exact optional
envelope as well as actions; existing messages without it retain prior behavior.
Fresh-device review requires settled finance sync, rebuilds a local plan with
destination keys and verifies unchanged records/context/outcome plus current
recurring eligibility. Receipt preparation is idempotent and cannot overwrite
attempted or committed execution. Provider/tool/credit contracts are unchanged;
the envelope is not sent to the model. Real cross-browser review, interrupted
publication and concurrent/prior-completion Apply acceptance remain release gates.
An interrupted unattempted preparation may retain an old session binding but no
plan. Its validated destination binding and plan now persist in one local write;
attempted, invalidated, committed or already-frozen execution is never rebound.
Real-Hive owner transition covers this boundary separately from browser evidence.

Startup transcript replay candidate: owner-admitted initial sync starts a detached
read of the existing local conversation journal. Only its validated immutable
pending messages enter the existing epoch-fenced, deletion-aware idempotent
publisher. No chat selection, empty context creation, generation, credits or
financial writes are added. Network work does not hold the local owner lease or
gate dashboard readiness. Local acknowledgment stays with the normal chat writer
to avoid concurrent snapshot replacement; repeated startup may therefore perform
an idempotent comparison until Sara acknowledges the journal. Real interrupted
upload, dashboard-only recovery and fresh-browser acceptance remain required.

Web sync finalization candidate: after a successful parent stage in an owned,
empty-outbox upload, skip only final goal payloads identical to those already
processed. Completed recurring parents deliberately differ from their final
state and must still finalize; new, changed and deleted payloads also retain the
fresh comparison/transaction path. Pending outboxes and native uploads do not
reuse parent checks. Financial admission, owner/dataset checks and dependency
ordering remain unchanged. Real sync, recovery and performance acceptance is
required separately from filtering and local persistence regression tests.

Named-goal bootstrap candidate: a complete stored title may narrow the existing
mandatory initial read only when exactly one nondeleted goal matches both the
input and the read tool's substring filter. Ambiguous names keep the original
bounded read. The saved result includes requestedQuery, so resumed exchanges
reuse the original filter without a new journal field or schema version.
Read references, snapshot validation, review and financial mutation boundaries
remain unchanged. Current-client Hive recovery and real-provider proposal checks
are not old-client cross-device, browser or Apply acceptance. Keep this candidate
unreleased until those relevant gates are assessed.

Current clarification scrolling anchors full message bubbles, including padding,
when taller than the chat viewport at
their top. Ordinary replies retain bottom scrolling, with one bounded correction
when lazy row layout expands the extent. Queued work checks the latest message
identity before moving a changed conversation. No answer/persistence/credit/tool
contract changes. Widget tests cover visible question, reachable Continue and
stale scroll exclusion; real web and native visual acceptance are separate gates.

Fresh generic goal creation may use a compact first-question prompt. Anchored
input and empty prior context exclude detailed goals, follow-ups, tool exchanges,
mandatory reads and final plans. Privacy, currency, language and reviewed-write
boundaries remain. No tool/schema, persistence or server credit changes. Provider
clarification compliance and actual cost/latency still require runtime acceptance.

Web credential preflight distinguishes a token fetch failure before dispatch from
an uncertain request outcome. Only a newly allocated, unsent request ID is removed;
existing IDs and every failure after fetch begins retain same-ID recovery. Owner
checks remain outside credential-error translation. The user receives a bounded
verification message, with no raw provider detail, automatic retry or credit claim.
Native transport, backend credit enforcement and financial data are unchanged.
Actual browser denial and successful streaming acceptance remain release gates.

Local account-history candidate: complete unambiguous requests with no filters
and at most20 recorded rows reuse the existing read projection and money/date
formatting. A private reader obtains the issued account reference, then activity;
it cannot alter the live session registry, cursors or operation budget. Larger
histories, ambiguity, invalid data and filtered/continuation questions retain
the existing paged tool flow. Current-snapshot validation and all local-reply
pending/recovery/clarification/action exclusions remain. Replies use ordinary
durable conversation persistence, never fabricated provider receipts or credits.
Real zero-generation/credit, saved answer and cross-device recovery gates remain.

Web upload comparison candidate: when the outbox is empty, independent nonempty
goal, occurrence, account and transaction comparison reads overlap. Every read
must succeed before upload stages begin. Each prefetched collection is consumed
once, so goal finalization and later bootstrap batches reread after prior writes.
Dependency-ordered writes, fresh per-candidate transaction/dataset checks, owner
admission and final lease validation remain intact. Pending-operation recovery
and native uploads retain their existing read order. No Sara schema, tool,
receipt, credit or financial authority changes. Real empty/populated sync,
concurrent-owner transition, ordered-write and interrupted recovery checks remain
release gates; comparison timing alone is not acceptance.

Account-history candidate: history/activity/transactions questions explicitly
include returned activity dates, credit/debit types and amounts in the final
message, distinguish a successful empty result and disclose pagination.
History/activity/transactions questions explicitly
resolve the supplied account name with list_accounts before reference-dependent
activity reads. Rejected references require lookup using the already supplied
name, not repeated name collection. Runtime reference validation is unchanged;
the instruction grants no authority and does not replace ambiguous-match handling.
Real provider correctness, token-budget and credit reconciliation remain release
gates. Unrelated prompt paths retain their existing guidance.

Local balance candidate: complete unambiguous balance questions may be answered
without generation after current-snapshot revalidation. This path requires a
configured currency and excludes plans, recovered/retry/tool turns, pending
clarification and prior action proposals. It uses the existing chat-message and
history persistence, with no fabricated provider receipt, allowance refresh or
paid suggestion call. Owner/conversation/source identity is checked after the
asynchronous validation. Real zero-call/zero-credit and recovery acceptance is
required before publication.

Current balance-query review: account-first wording (including possessives) may
use the existing read-only namedBalance fact only for a complete balance question.
Full-snapshot uniqueness, archived/deleted/invalid balance rejection and the
existing owner/snapshot checks remain required. Compound mutations and historical
queries retain the tool flow. This does not grant action/navigation authority or
change credits, request recovery, schemas or model routing. Provider acceptance
and latency measurement are still required before publishing this extension.

Every new feature or changed business rule must be reviewed for Sara compatibility,
including changes made only in the manual UI. The product QA contract is
`test/contracts/sara_feature_compatibility.json`; it is separate from local coding
tools and contains no credentials, device IDs or historical acceptance claims.

## Required change workflow

1. Run `dart --packages=.dart_tool/package_config.json tool/check_sara_compatibility.dart`.
   Read the affected feature's sources, boundary, tools, actions, destinations,
   regression tests, smoke flows and native checks. Read `docs/CURRENT_CONTEXT.md`
   for active failures; older checkpoint prose is historical, not current state.
2. For each behavior change, review its UI/service/model rule against Sara's
   request schema, prompt, read projection/reference, deterministic validation,
   review disclosure, execution, receipt/recovery and shipped help. Review the
   backend schema and old pending-request compatibility too. A changed rule must
   not leave Sara advertising or executing the old behavior.
3. Add new source files to a specific feature, or add a feature entry. Record an
   explicit boundary for manual-only behavior; do not silently expose a tool.
   Map every new tool/action/destination and add appropriate help/retrieval cases,
   positive and rejected examples, and regression tests. Existing help IDs each
   require a platform-correct retrieval example.
4. Update the affected entry's `review` with the concrete compatibility decision.
   Only after reviewing the source diff and mappings, copy the current fingerprint
   printed by the checker into `reviewedSourceSha256`. There is deliberately no
   automatic baseline-refresh or bypass option. A fingerprint acknowledges review;
   it does not claim testing or native acceptance.
5. Run `bash scripts/test_sara_compatibility.sh`. It validates the manifest, runs
   the mapped Flutter tests, then the backend tests, including the shared wire
   corpora. It exits nonzero on failure. Ordinary `flutter test` also discovers
   `sara_feature_compatibility_test.dart` automatically.
6. Run the impacted native/provider cases from `nativeChecks`, using the mapped
   Maestro flows as entry points, not proof of every chat capability. Capture the
   actual provider output, review, one Apply, persistence, restart and peer sync
   when relevant. Include stale owner/snapshot, denial and interrupted recovery
   cases for changed mutation families. Record results/blockers in
   `docs/SARA_ACCEPTANCE.md`; update feature flags only after required acceptance.

For local QA, wrap commands with the configured external artifact runner and
retain failures. CI may use its own test workspace. Neither checker nor regression
command sends paid requests, changes credits, boots devices, or deploys code.

## Enforcement and limits

- All Dart app sources, backend source/schema files, native bridge code and listed
  platform/security configuration have exactly one feature owner. New files,
  deleted files, changed contents, stale links and duplicate ownership fail.
- Runtime tool/action/destination enums must exactly match the manifest and each
  mapping must have a feature owner. Every help document has a working retrieval
  case, including the web notification restriction.
- Both standard phone smoke launchers run `--smoke` compatibility checks before
  build/install/UI mutation. This fast gate runs the manifest/runtime-inventory/
  retrieval tests; the full compatibility command runs the broader regression set.
  Direct Maestro or custom device commands must run the same preflight explicitly.
- Negative gate tests verify that added/changed/deleted sources and stale test/flow
  references fail. They use temporary fixture files, not app state or fake provider
  responses.
- No static manifest can establish semantic equivalence or reliable model behavior.
  Source fingerprints force review even when names stay unchanged; behavioral
  tests and real provider/native evidence are still necessary. Editing the
  manifest alone never closes an existing failure or authorizes public rollout.
- Shipped configuration/help changes require the same review. A new source root
  or programming language must be added to `inventory`; asset-only changes still
  need review if they change feature meaning or accessibility.

Keep this gate and its tests as product QA. Machine-specific orchestration rules,
local adapters and generated evidence remain outside published application code.
# Web sign-in logo compression

Plain inflation definitions now enter the existing compact concept prompt only
under its original fresh-conversation and no-tool/no-goal-read guards. Calculation,
personalized and mixed-mutation prompts retain the full path. Real candidate
request611input tokens/1credit versus public3471tokens/2credits; models/prices
unchanged. Published web3910cc93fa9e026a matches the tested candidate; real public
reply/balance recovery, sign-out/relogin and198unchanged-record checks passed.
This does not certify native builds or a universal response-time guarantee.

The web sign-in mark uses lossless WebP with identical decoded RGBA pixels and
ICC profile. Native retains the original PNG. This changes asset selection only;
authentication, ownership, navigation, credits and persistence are unchanged.
Candidate web build and real sign-in/recovery acceptance remain required before
publication; asset-substitution visual checks are not full release acceptance.

