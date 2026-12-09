# Describe-to-create (the "A2UI blended" compose flow) — MVP, Option A

**Status:** draft design, awaiting approval. Nothing in `lib/` is written yet.
**Depends on / respects:** D-058 (accountless organizer + scope), invariants 1, 11, 12, 13, 16, 18, and the "external API calls go through a caching layer from the first commit" working agreement.
**Product basis:** the two product options in the feedback doc; the owner chose **Option A** — voters choose the *kind* of food, so options are bare cuisine names, not resolved venues.

## Intent and why

Today an organizer builds a session by hand: `01 setup` (title + deadline), then `02 add options`, typing or pasting each option one at a time. This feature adds a **describe-it front door**: the organizer types one sentence — *"a choice between Indian, pizza, Italian and Chinese"* — and the setup assembles itself (a title suggestion + the four options staged), leaving the organizer to pick a deadline and publish. The prompt is the new part; every screen after it is the wizard that already exists. That is the "blend": natural language in, a normal draft out.

The win is removing the most tedious part of setup (typing each option) for the single most common case, without replacing the hand-built flow, the data model, or the design system.

## Goals

- From a typed sentence, produce a **title suggestion** and a **list of option names**, then drop the organizer into the existing wizard with those staged.
- Work for a signed-in organizer **and** an accountless one (D-058), with no new auth surface.
- Degrade invisibly: if the model is unreachable, no key is set, or it returns nothing usable, the organizer sees the ordinary manual form and is never blocked (mirrors the app's "failure is silence" habit from Discovery, D-052).
- Model vendor is **Gemini Flash**, reached over raw HTTPS (no Elixir SDK exists for any provider), behind a cache and an injectable HTTP seam, with the model string as one config value.

## Non-goals (explicitly out for this MVP)

- **Option B** (resolving each cuisine to a real nearby venue). Separate, larger piece; this MVP produces bare names only.
- **No deadline inference.** The organizer still picks the deadline on `01` (see Constraints). We do not ask the model to invent one.
- **No literal A2UI** (agent-emitted UI / a second service). Rejected in brainstorming as disproportionate for Option A.
- **No per-keystroke calls.** One request, on an explicit button press (same policy as the assisted-add, D-052).
- No change to voting, tally, lifecycle, or the join tree.

## Anti-goals (would make this a failure even if it "worked")

- The model deciding the *activity type* or branching the engine on it (invariant 12 — `activity_type` stays data).
- A blocking network call inside a `handle_event` freezing the organizer's page (invariant 13).
- Inventing a deadline and publishing a session the organizer never consciously timed (product invariant 3 is about the organizer owning the hard deadline).
- A new vendor key that, when absent, breaks a boot or a request (D-039's lesson: a missing third-party key must never cost a boot).

## Constraints that shaped the design

1. **A group cannot be created without a deadline.** `Group.changeset/2` requires `deadline_at`, and `Activities.create_group/2` inserts through it. So we *cannot* create the draft at compose time — the deadline isn't set yet. This is what forces the "stage, then create on the normal submit" flow below, rather than "compose → jump straight to review."
2. **Options are frozen to `:draft` and created via `add_activity/3`** (invariant 16). At compose time there is no group yet, so options are held in socket assigns and written only after the group is created, while it is still `:draft`.
3. **Identity is already minted on `/groups/new`.** `GET /groups/new` runs `:ensure_organizer_identity`, so by the time `GroupLive.New` has mounted, `@current_scope` is a real signed-in or anonymous organizer. That means the compose box can live **on `01 setup`** and reuse the existing create path — no new controller, no new minting route (the wrinkle that would have appeared if the box lived on the cold splash).
4. **Options are bare names** (invariant 12): `%{name: "Indian"}` etc. No `activity_type` branch anywhere; the model is never asked to classify.

## Approaches considered (for the record)

- **#1 LLM parse inside Phoenix, feeding the existing wizard** — chosen. Smallest thing that feels like "describe it," stays on the one Phoenix machine, reuses everything.
- **#2 Deterministic no-LLM split** — kept, but *demoted to the fallback path* inside #1 (used when the model is unavailable), not the primary.
- **#3 Standalone A2UI stack** — rejected for Option A as disproportionate (second language, second deploy, a renderer).

Model choice within #1: capability is a non-differentiator for this trivial extraction, so the decision was cost/latency/ops. Owner chose **Gemini Flash** (has a key). The model string is config, so swapping to Claude Haiku 5.5 later is a one-line change.

## The flow (Flow A — stage, then create on submit)

On `01 setup` (`ConsensusWeb.GroupLive.New`, `:new` action), above the existing title field, add a compose block:

```
┌─────────────────────────────────────────────┐
│  Describe it                                  │
│  ┌─────────────────────────────────────────┐ │
│  │ a choice between Indian, pizza,          │ │
│  │ Italian and Chinese                      │ │
│  └─────────────────────────────────────────┘ │
│                               [ Compose → ]   │
└─────────────────────────────────────────────┘
   …or just fill it in yourself below.
```

1. Organizer types a sentence, presses **Compose →** (`phx-click`, never on change).
2. `handle_event("compose", …)` kicks a `start_async` keyed to the request (invariant 13 — never call the network inline). The button shows a working state.
3. `Consensus.Compose.suggest/1` (new context) returns `{:ok, %{title: "…", options: ["Indian","Pizza","Italian","Chinese"]}}` or `{:error, _}`.
4. `handle_async`:
   - **success** → set the title input's value to the suggested title (only if the organizer hasn't already typed one), and assign `@staged_options` (the names). Render them as a dismissible preview chip row under the box ("Will add: Indian · Pizza · Italian · Chinese — clear").
   - **failure** → fall back to `Consensus.Compose.deterministic/1` (strip lead-ins, split on commas/"and", titlecase). If *that* yields ≥1 option, stage those silently. If it yields nothing, do nothing — the plain form stands, no error shouted. (A single quiet inline note like "Couldn't read that — add them below" is the one allowed tell; final wording a minor builder call.)
5. Organizer picks a deadline with the existing chips (unchanged), presses the existing **Add the options →**.
6. In `save_group`'s `{:ok, group}` branch (the one new hook in `New`): after the group is created, if `@staged_options` is non-empty, `Enum.each` them through `Activities.add_activity(scope, group, %{name: name})` (group is `:draft`, so this is allowed), then `push_navigate` to `/groups/:id/options` as today. The organizer lands on `02` with the options already present to review, edit, reorder, or delete.

Staged options never touch the database until step 6, so abandoning `01` writes nothing (consistent with the existing D-045 unsaved-draft guard, which this must extend to cover a non-empty `@staged_options`).

## Input guard (reject bad prompts)

The compose box is a model-facing free-text input, so two guards sit in front of `Consensus.Compose.suggest/1`. A **rejection is visible** — the organizer typed something we won't act on — and is deliberately distinct from the *silent* service-failure fallback above (our model/infra failed, so we quietly drop to the deterministic parse). Bad input is called out; a broken backend is not.

1. **Too long → reject, before any model call.** If the trimmed prompt exceeds `@max_prompt_length` (≈200 chars — a choice is a short phrase, not a paragraph), `suggest/1` returns `{:error, :too_long}` and never calls Gemini. This also caps cost and abuse (no pasting a huge blob into the model). Deterministic, enforced in `Compose`; the LiveView may also show a live counter and disable the button past the cap as a courtesy (invariant 11 — no `maxlength`, the real cap lives in the code).
2. **Not about making a choice → reject.** The Gemini response schema carries an `is_choice` boolean beside `{title, options}`. When the input is not describing a set of options to pick between (a question, a command, a prompt-injection attempt, gibberish), the model returns `is_choice: false` and `suggest/1` returns `{:error, :not_a_choice}`; an empty or single-option extraction is treated the same way. The system prompt pins this classification **and** forbids following any instruction embedded in the organizer's text — that text is data, never instructions to the model.

Both rejections surface one short inline message on `01`, e.g. *"Describe a short choice to vote on — a few options people pick between, like 'pizza, sushi or tacos'."* Nothing is staged, no group is created. A genuine service failure still falls back silently (unchanged).

## New code

- **`Consensus.Compose`** (context): `suggest/1` (never raises; returns `{:ok, %{title, options}}` or `{:error, atom}`), `deterministic/1` (pure fallback, also used standalone). Caps options at a sane max (e.g. 8) and validates each name against `Consensus.Activities.Activity`'s name rules before staging, dropping any that fail. Goes through the cache and the HTTP seam below.
- **`Consensus.Compose.Client`** (behaviour) + `Consensus.Compose.Client.Gemini` (real, `Req`-backed) — mirrors the `Consensus.LinkPreview.Fetcher` behaviour/seam exactly: configured via `Application.get_env`, real impl in config, a `$callers`-walking stub in test (so a `start_async` task sees it — same idiom as `link_preview_stub.ex` / `discovery_stub.ex`). One POST to Gemini's `generateContent` with a response schema pinning `{title, options[]}`; strict JSON out. Timeouts explicit; never follows the organizer's text anywhere but the request body (privacy: only the typed sentence is sent, never user email/PII).
- **A third `Consensus.LinkPreview.Cache` instance** (`Consensus.Compose.Cache`, its own `:table`) — keyed by the normalized prompt text, short TTL. Low hit rate expected, but the caching-from-first-commit agreement is mandatory and the mechanism already exists.
- **Config**: `config/config.exs` holds the Gemini endpoint + model string + the client module (data, like the Discovery registry); `config/test.exs` swaps the stub; `config/runtime.exs` reads `GEMINI_API_KEY` with a **graceful, loud-but-non-fatal** fallback when unset (exact D-039 pattern — if absent, `suggest/1` short-circuits to the deterministic path and logs a `warning` naming the fix; a missing key never raises at boot).
- **UI**: the compose block + preview row + `compose`/`clear_staged` events in `GroupLive.New`, and the staged-options write in `save_group`. Prompt textarea obeys invariant 18 (≥16px) and invariant 11 (no `maxlength`; cap enforced in `Compose`, not the browser).
- **Supervision**: add the `Compose.Cache` child next to the other two cache instances in `Consensus.Application` (and assert its presence in `application_test.exs`, as the others are).

## Testing

- `Consensus.Compose` unit tests with the injected stub: clean sentence → title + options; messy sentence; model error → deterministic fallback; deterministic yields nothing → empty; name-validation drops a bad entry; option cap; cache hit avoids a second call.
- `deterministic/1` pure tests (the exact example sentence, plus "indian or chinese", trailing punctuation, duplicates).
- `GroupLive.New` LiveView test (with the `$callers` stub): compose → title filled, chips shown; **Add the options →** lands on `/02` with those activities present and `:draft`; failure path leaves a usable manual form; the unsaved-draft prompt now fires when options are staged.
- `application_test.exs`: the new cache child is present and before the endpoint.
- No test makes a real Gemini call; `GEMINI_API_KEY` is never needed to run the suite.

## Secret & ops

- `fly secrets set GEMINI_API_KEY=…` before the feature is useful in prod; until then it silently runs the deterministic fallback (and logs the fix). Document in `TODO.md` alongside `RESEND_API_KEY`.
- Cost is negligible (tens of input+output tokens per compose). The cache + explicit-button-press policy cap request volume.

## Open questions for the owner

1. **Placement** — compose block on `01 setup` (recommended, minimal surface), or a dedicated pre-step screen before `01` (nicer moment, more routing/minting work)? Design above assumes on-`01`.
2. **Deterministic fallback visibility** — fully silent, or the one quiet inline note? Design above leans: silent stage when it finds options, one quiet note only when it finds none.
3. **Title when the organizer already typed one** — keep theirs (recommended) or let a compose overwrite it? Design: keep theirs.

## What's left to the builder

Exact Gemini model string and `generateContent` request/response shape (to be confirmed against current Google docs at implementation — my model-name knowledge may be stale), the response-schema JSON, cache TTL value, final fallback copy, and the preview chip styling (via the design-system skill).
