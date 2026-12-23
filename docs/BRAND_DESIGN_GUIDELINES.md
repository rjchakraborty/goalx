# GoalX brand and interaction guidelines

This is the required design contract for all GoalX implementation, improvement,
asset generation and visual QA. Read it before changing a visible surface,
including generated Gemini plans, empty states, animation and transitions.
It records the owner's settled direction; it does not certify runtime acceptance.

## Direction and scope

GoalX should feel minimal, sleek, personal and quietly premium, between premium
and casual. Use familiar Material controls and a clear, Notion-like hierarchy.
Structure comes from alignment, grouping and space. Character comes from the
existing restrained blue and abstract goal-state atmosphere, not visual clutter.
Preserve current copy, actions, navigation, financial meaning and persistence
unless a separate functional change is requested. Do not choose a new style or
font because a reference, library, generated asset or plugin uses one.

The Indian context calls for readable money, plain language and emotional safety.
Do not assume all users share an age, income, language or taste. Currency follows
the app's existing setting; illustration must not imply bank connectivity,
automatic transfers, investment returns, affordability or guaranteed achievement.

## Sara's voice

Use warm, natural language for the assistant. Attribute age requirements, account
access and service policies to GoalX's AI features rather than describing Sara
as a person subject to those restrictions. For example, use “Before we chat”
and explain the18+ requirement for GoalX's AI guidance; avoid “Sara is for adults.”
Keep consent, provider data sharing and accuracy limits clear. Do not weaken the
age gate or introduce personal family details into product or store copy.

## Source ownership

| Concern | Source of truth |
|---|---|
| Neutral and blue palette | `lib/theme/goalx_palette.dart` |
| Theme and effective typography | `lib/utils/app_theme.dart` |
| Selected/error/info foreground and background pairs | `lib/theme/interaction_state_colors.dart` |
| Gaps, radii, borders, sizing, timing and curves | `lib/theme/design_tokens.dart` |
| Typography access | `lib/theme/text_style_manager.dart`, inheriting the theme |
| Font files and weights | `assets/fonts/`, declared in `pubspec.yaml` |
| Icons and account semantics | `lib/theme/app_icons.dart`, `lib/theme/account_colors.dart` |
| Meaningful goal atmosphere | `lib/widgets/goal_state_backdrop.dart` |
| Welcome atmosphere | `lib/screens/auth_screen.dart` |
| Shared empty-state layout | `lib/widgets/empty_state_widget.dart` |
| Orientation and responsive sizing | `lib/widgets/device_orientation_gate.dart`, `lib/utils/responsive_utils.dart` and native manifests |

Reuse these owners. Do not introduce screen-specific palettes, a second theme,
duplicate typography scales or independent animation constants. The effective
TextTheme currently differs from some legacy token/fallback sizes: use the
TextTheme roles below, not an old fallback as a new design specification.
If code conflicts with this contract, record the mismatch and make a scoped
repair; do not silently redefine the brand around the mismatch.

## Colour and contrast

| Role | Light | Dark |
|---|---|---|
| Canvas | `#F7F7F5` | `#171717` |
| Main surface | `#FFFFFF` | `#202020` |
| Muted surface | `#F1F1EF` | `#282828` |
| Primary text | `#191919` | `#F7F7F5` |
| Supporting text | `#62605A` | `#B5B5B5` |
| Blue accent | `#2563EB` | `#8AB4F8` |
| Blue information surface | `#EFF6FF` | `#172554` |
| Blue information foreground | `#1E3A8A` | `#DBEAFE` |

- Black/white remain the main action colours. Blue denotes focus, selection,
  links, progress and information. Use theme roles rather than copying hexes.
- Existing red/green/warning roles retain financial and error meaning; they are
  semantic exceptions, not additional decorative brand colours. Pair them with
  text, signs or icons so colour is never the only signal.
- Titles, values, actionable labels and important instructions use opaque
  `onSurface`. Supporting text uses opaque `onSurfaceVariant`. **Do not make all
  text grey**, fade text to create hierarchy, or put essential copy in disabled
  styling. Choose size, weight and spacing for hierarchy.
- Border/outline colours are for geometry, never badge or label text. A semantic
  warning colour also needs a verified foreground/background pair; its meaning
  alone does not establish readable contrast. Audit compact metadata as text.
- Require at least 4.5:1 for normal text, 3:1 for large text and meaningful
  graphical/control boundaries against the actual rendered surface. Preserve
  the stronger contrast of existing paired interaction roles. Check focus,
  selection, pressed, error and theme-transition frames, not only settled colours.

## Typography

Montserrat is the single bundled family. Use regular400, medium500, semibold600
and bold700 by role. Do not add runtime font downloads, another family, thin
body text, decorative fonts or all-bold pages. Keep body tracking natural;
the existing display/headline tracking is -0.5. Preserve native text scaling.

| Effective theme role | Logical size | Weight | Use |
|---|---:|---:|---|
| displayLarge/Medium/Small | 32/28/24 | 700 | Sparse brand/hero hierarchy, not every heading |
| headlineLarge/Medium/Small | 22/20/18 | 700/600/600 | Page/section hierarchy |
| titleLarge/Medium/Small | 16/15/14 | 600 | Card and control hierarchy |
| bodyLarge/Medium | 16/14 | 400 | Main copy/supporting copy |
| labelLarge/Medium | 14/12 | 500 | Control labels and compact metadata |
| bodySmall | 12 | 400 | Secondary metadata |

The existing11px labelSmall is restricted to nonessential metadata; do not use
it for financial values, instructions, errors or primary actions. Essential
supporting text must remain comfortably readable. Keep copy in small related
groups with a clear heading and one primary next action. Artwork does not replace
the title, explanation, validation or CTA. Preserve money precision and locale
formatting; never truncate a value users must verify. Wrap instead of shrinking
text or suppressing accessibility scaling. Do not add gratuitous text to artwork.

## Layout, surfaces and interaction

- Use the4px base/8px rhythm: gaps4/8/12/16/24/32/40/48/64 logical pixels.
  Screen inset16; normal card padding16; compact12; roomy20. Use24 between
  distinct sections and8–12 inside related groups as the starting pattern.
- Align headings, fields, card edges and CTAs to one content grid. Related content
  belongs together; larger gaps distinguish groups. Avoid arbitrary white-space
  islands, nested borders around every paragraph and unnecessary card stacks.
- Controls/input/button radius12, cards16, feature surfaces20, overlays24,
  compact chips8. Use pill/circle only for an existing component role.
- Standard border1, emphasized1.5 and focus/selection2. Use semantic border
  pairs; do not invent a different outline for each field or imply selection
  with shadow alone. Keep low elevation1–2 for grouping;4 only when a raised
  surface needs clear separation. No heavy shadows or glass effects by default.
- Minimum interactive target48x48. A40px visual button still needs48px hit area.
  Preserve Material ripple, focus and disabled feedback and native adaptive
  geometry with GoalX's colours. Controls must not be covered by keyboard,
  persistent navigation, FAB, safe areas or transient feedback.
- Keep scrollable forms/overlays usable with enlarged text and keyboard. Respect
  existing centered content bounds on wide screens rather than stretching forms.
- Owner policy: phones and devices up to7 inches are portrait only; larger
  tablets/iPads are landscape only. Logical-width breakpoints are implementation
  heuristics, not proof of physical diagonal. Verify actual target devices,
  rotation attempts and split-window behavior against the policy.

## Background character and goal meaning

Use sparse, soothing blue-to-neutral washes on low-density surfaces. Keep busy
forms, finance cards and chat content readable on stable surfaces. No multicolour
gradients, rich saturated full-screen fills, decorative noise or moving wallpaper.

The welcome screen uses the existing static radial wash. Goal Details uses
`GoalStateBackdrop`: contour/fill follow real normalized ledger progress, pace
provides a small directional cue, and completion settles the contour. Keep the
existing low opacity, geometry limits and dark-theme treatment. The backdrop is
decorative, noninteractive and excluded from semantics. Explicit progress/status
text remains the source of meaning. Do not map delayed goals to harsh alarm
colours or invent emotional states unsupported by app data.

## Empty states, illustrations and mascots

Owner-delegated selection: use the friendly rounded waypoint/path companion.
It gives sparse screens a recognizable, welcoming focal point while preserving
the minimal finance layout. Keep the same silhouette across states; change the
surrounding path/container motif to communicate context. Future animation may
give it a gentle entrance, then settle. Validate warmth and discoverability with
users before treating either as an engagement result.

Task207 introduces local static vector goal/path artwork in the shared widget,
selected through explicit caller intent. **Complete runtime acceptance remains
pending**; this document does not certify the artwork. Error and completed-goal
callers retain their existing icons. Extend through that shared owner, one scoped
task at a time. Static artwork requires no animation library, timer or fetch.

- Selected direction: warm abstract goal/path/reserve illustrations using the
  same blue, neutrals, rounded geometry and restrained outlines. The owner
  delegated this choice. Add a small friendly shape/detail for warmth; keep the
  main goal/path motif recognizable. A full recurring mascot is not selected.
  Review the concrete artwork in context before accepting it; this direction
  does not prove increased happiness, attention or engagement.
- Attention hierarchy: the small blue waypoint provides one welcoming focal
  point, followed by the readable title and primary action. Prefer this subtle
  character over a large mascot: it fits the premium/casual direction without
  crowding the screen or making financial setbacks feel playful. Treat warmth
  as a design intention; do not claim a measured engagement improvement.
- Character brief: use a softly rounded waypoint as the recurring friendly
  detail within the path motif. A tiny calm expression is optional on genuine
  first-use empty states; it must remain subordinate to the state title and CTA.
  The intent is a welcoming invitation to start, not pressure to save or spend.
  Avoid expressions of disappointment, urgency or judgment about a user's money.
- Apply the motif by state, rather than placing the same happy graphic everywhere:

  | State | Illustration brief |
  |---|---|
  | No saving goals | Short open path and friendly starting waypoint; no completed target |
  | No accounts | Simple empty reserve/container beside the waypoint; no balance or bank claim |
  | No transactions | Quiet path with unfilled record markers; no money movement or success cue |
  | No search results | Neutral path ending beside a small search motif; no celebration or failure face |
  | No archived records | Resting folder/path motif; no invitation to delete or archive data |
  | Loading or sync error | Keep distinct progress/error feedback; do not substitute cheerful empty artwork |

  These are asset briefs, not new state detection rules. Resolve the state from
  explicit caller intent; never infer it from translated title/message strings.
- Match the specific state: no goals, no accounts, no transactions and no search
  results differ. Loading is not empty; failure is not empty. Do not display a
  celebration or completed-goal graphic when stored data has not confirmed it.
- Keep the existing readable title, explanation and useful action. Preserve
  labels/selectors, keyboard space, reachability and compact layouts. Decorative
  art should be smaller in constrained windows and never push the CTA offscreen.
- Prefer locally bundled vector/static artwork first, with a static fallback
  for every animation. Reuse one illustration language across states. No remote
  artwork fetch, financial private data in assets, unlicensed stock character,
  childish multicolour sticker pack, added slogan or large distracting face.
- Decorative images/animation contribute no duplicate accessibility nodes.
  Meaning remains in the existing semantic title/state and action.

## Motion, transitions, Rive and Lottie

Future motion must inherit this contract. A library is a renderer, not a new
visual identity. Use existing duration tokens100/150/200/300/400ms and curves;
normal control transitions200ms, route/surface/atmosphere transitions300ms are
starting points. Prefer easeOut/easeIn/easeInOut cubic; the existing bouncy token
is not a default endorsement of spring/bounce effects.

- Use motion to explain a state change or continuity. Keep it subtle and bounded;
  no flashing, parallax, shake, confetti, rubber-band money values or perpetual
  decorative loops. Enter once and settle for empty-state character by default.
- Respect MediaQuery disableAnimations and platform disableAnimations/reduceMotion
  as the existing backdrop does. Show the stable meaningful frame immediately.
  Pause offscreen/background animations; avoid unnecessary timers/rebuilds.
- Never delay submit, error, retry, dismiss or navigation for decoration. Animation
  must not reset controllers, draft data, receipts, keys, ownership or focus.
  Show loading while a real request is pending; success only after persistence.
- Transient actionable feedback changes atomically at full opacity. Do not fade
  its title or Undo/retry labels: Task228 native transition frames confirmed
  loss of contrast from a whole-card fade. Other motion keeps existing tokens
  and reduced-motion rules; this exception does not remove app-wide animation.
- Rive/Lottie assets must be local, licensed, theme-aware and compatible with
  existing blue/neutral roles, sizes and geometry. No baked-in fonts/copy or
  incompatible asset colours. Verify both themes and the static fallback.
- Review dependency/package size and startup/frame cost before adopting a
  renderer; prefer existing Flutter animation for simple shapes. No new cloud
  service or recurring asset delivery cost. Do not add a renderer speculatively.
- Capture beginning, meaningful intermediate and final frames. Verify tap/keyboard
  access during transition, reduced motion, interruption, restart and navigation
  away. A settled screenshot or static contrast calculation alone is insufficient.

## Required change and QA gate

Before approving a new illustration or motion asset, compare it with the shared
waypoint artwork in `lib/widgets/empty_state_widget.dart` and the existing theme
in context. Keep its rounded silhouette, restrained blue/neutral treatment and
small supporting scale. Preserve the readable title and next action as the main
content. A new asset must fit these rules even when its renderer offers more
expressive defaults. Record any deliberate departure for owner review before
implementation; do not silently substitute a different character or font.

1. Read this file plus current source and identify the shared component owner.
2. Record the targeted change and states in the existing task queue/design checklist.
   Use existing current private screenshots as the visual baseline; keep secrets
   and private screenshots out of Git and generated design assets.
3. Preserve functional copy/flows and reuse central roles. A new mascot, font,
   palette or broad redesign needs an explicit owner decision.
4. Run affected real Maestro flows and inspect individual screenshots/UI state on
   iOS and Android. Include normal/enlarged text, light/dark, keyboard, empty,
   loading/error and orientation variants relevant to the change. Check runtime
   and persisted/provider state whenever outcomes depend on them.
5. For motion, include reduced motion and intermediate-frame contrast/performance.
   Mark each state PASS/FAIL/BLOCKED/NOT VERIFIED with exact evidence. Never mark
   app-wide design acceptance from one component test or a generated mockup.
6. Update `docs/DESIGN_COVERAGE_CHECKLIST.md`, `docs/CURRENT_CONTEXT.md` and
   `docs/PROJECT_MEMORY.md` after verified changes. Update this contract and its
   centralized owner together when an explicitly approved design decision changes.
