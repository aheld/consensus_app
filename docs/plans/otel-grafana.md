# OpenTelemetry → Grafana Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Instrument the app with OpenTelemetry (HTTP, Ecto, and the Gemini compose call) and export OTLP — to the console in dev, to Grafana Cloud in prod — with the backend chosen entirely by env vars, not code.

**Architecture:** Vendor-neutral OTel. Auto-instrument Phoenix/Bandit/Ecto, add one custom span around the Gemini call, and export via the standard `OTEL_EXPORTER_OTLP_*` env vars. "Grafana" is just where those vars point; swapping to Honeycomb/SigNoz later is an env change, no code. This sits alongside the existing `:telemetry`/LiveDashboard metrics and `Discovery.Telemetry` log handler — it does not replace them.

**Tech Stack:** Elixir 1.20, Phoenix 1.8 (Bandit), Ecto/SQLite; `opentelemetry_api`, `opentelemetry`, `opentelemetry_exporter`, `opentelemetry_phoenix`, `opentelemetry_bandit`, `opentelemetry_ecto`.

**Spec:** this document (the design is short and lives in the Design section below).

## Design (decisions, made)

- **OTel is vendor-neutral; the backend is config.** Export via standard `OTEL_EXPORTER_OTLP_ENDPOINT` / `OTEL_EXPORTER_OTLP_HEADERS`. No Grafana-specific code.
- **Dev: stdout exporter.** Traces print to the console — no account, instant feedback.
- **Prod: OTLP → Grafana Cloud** (free tier). Its auth is basic-auth: `Authorization: Basic base64("<instanceID>:<token>")`, carried in `OTEL_EXPORTER_OTLP_HEADERS`; endpoint is Grafana's OTLP gateway URL. Both are **Fly secrets**, never in the repo. Absent ⇒ exporter is disabled (no spans leave the box), never a boot failure (same spirit as the mailer/`GEMINI_API_KEY` fallbacks, D-039).
- **The deployed app must reach the Grafana OTLP host** (prod egress). Note it in `TODO.md`; it is not a concern for dev/tests.
- **One custom span** around `Consensus.Compose.Client.Gemini.generate/2`, attributes `gen_ai.request.model`, `compose.prompt_length`, `compose.option_count`, `compose.is_choice`, `compose.outcome`. Runs after the compose plan so the module exists.
- **Not replaced:** `ConsensusWeb.Telemetry` (LiveDashboard metrics) and `Consensus.Discovery.Telemetry` (the `[lookup]` log lines) stay as they are.

## Global Constraints

- No secret in the repo; Grafana endpoint + auth header are Fly secrets, read in `runtime.exs`.
- A missing/!set exporter config must never fail a boot or a request.
- Do not touch the single-machine / migration / boot-check invariants; this adds children/setup only.
- `mix precommit` must pass; `mix deps.get --check-locked` and the CI docker boot must stay green (the new deps are added to `mix.lock`).

## Review Focus

- **Exporter env unset in prod** → app boots, spans are simply not exported (no crash, no retٝry storm). Pinned in Task 1 (manual boot verification + a config test).
- **Grafana endpoint unreachable / 401** → the OTel batch processor drops/retries in the background; it must never block or crash a web request. Verified by design (async batch processor) and noted in Task 1.
- **A span opened around a failing Gemini call** → the span still closes and records the error outcome, never leaks or crashes the LiveView. Pinned in Task 2.

---

### Task 1: Base instrumentation + exporter config (independent of compose)

**Files:**
- Modify: `mix.exs` (+ the six OTel deps), `mix.lock` (via `mix deps.get`)
- Create: `lib/consensus/telemetry/otel.ex` (`Consensus.Telemetry.Otel.setup/0` — calls `OpentelemetryPhoenix.setup/1`, `OpentelemetryBandit.setup/0`, `OpentelemetryEcto.setup([:consensus, :repo])`)
- Modify: `lib/consensus/application.ex` (call `Consensus.Telemetry.Otel.setup()` in `start/2`, before the supervisor starts the endpoint)
- Modify: `config/config.exs` (OTel resource `service.name = "consensus"`, batch processor), `config/dev.exs` (stdout exporter), `config/test.exs` (exporter `:none` / `:otel_exporter_stdout` muted so the suite is quiet), `config/runtime.exs` `:prod` (read `OTEL_EXPORTER_OTLP_ENDPOINT` + `OTEL_EXPORTER_OTLP_HEADERS`; disable exporter when unset)
- Modify: `TODO.md` (Grafana OTLP endpoint + token as Fly secrets; the prod egress host)
- Test: `test/consensus/telemetry/otel_test.exs`

**Interfaces:**
- Produces: `Consensus.Telemetry.Otel.setup() :: :ok` (idempotent attach of the instrumentation handlers).

- [ ] **Step 1: Add deps** — add the six packages to `mix.exs`; run `mix deps.get`; `mix compile --warnings-as-errors`.
- [ ] **Step 2: Write a failing test** — `test "setup/0 attaches without raising and is idempotent"` calls `Consensus.Telemetry.Otel.setup()` twice and asserts `:ok` both times; `test "prod exporter is disabled when OTLP env is unset"` (exercise the `runtime.exs` branch via a small pure helper `Consensus.Telemetry.Otel.exporter_config(env_map)` returning `:none` for an empty map and the OTLP tuple when endpoint+headers present).
- [ ] **Step 3: Run, verify fail.**
- [ ] **Step 4: Implement** `setup/0` + `exporter_config/1`; wire `config.exs`/`dev.exs`/`test.exs`/`runtime.exs`; call `setup/0` from `Application.start/2`. Document secrets + egress host in `TODO.md`.
- [ ] **Step 5: Verify** — `mix test test/consensus/telemetry/otel_test.exs`; then **manual boot check**: `iex -S mix phx.server`, load a page, confirm a Phoenix request span and an Ecto query span print to stdout. Record the result in the commit message.
- [ ] **Step 6: Commit.**

### Task 2: Span around the Gemini compose call (run AFTER the compose plan)

**Files:**
- Modify: `lib/consensus/compose/client.ex` (wrap `Gemini.generate/2`)
- Test: `test/consensus/compose/client_gemini_otel_test.exs`

**Interfaces:**
- Consumes: `Consensus.Compose.Client.Gemini.generate/2` (from `docs/plans/describe-to-create-impl.md`), the OTel API from Task 1.

Wrap the body of `generate/2` in `OpenTelemetry.Tracer.with_span "compose.gemini"` and set attributes `gen_ai.request.model`, `compose.prompt_length`, and — once known — `compose.option_count`, `compose.is_choice`, `compose.outcome` (`:ok` / `:not_a_choice` / `:unavailable`). On error, `OpenTelemetry.Tracer.set_status` to error and still close the span.

- [ ] **Step 1: Write a failing test** — using OTel's in-test span collector (`:otel_simple_processor` / the `OpenTelemetry` test exporter configured in `test.exs`), assert that calling `Gemini.generate/2` through the stub emits one span named `"compose.gemini"` carrying `compose.outcome`.
- [ ] **Step 2: Run, verify fail.**
- [ ] **Step 3: Implement** the span wrapper.
- [ ] **Step 4: Run, verify pass**, then `mix precommit`.
- [ ] **Step 5: Commit.**

---

## Self-review notes

- **Dependency:** Task 1 is fully independent of the compose feature. Task 2 depends on `Consensus.Compose.Client.Gemini` existing, so this plan runs *after* `describe-to-create-impl.md`.
- **Shared files with the compose plan:** `mix.exs`, `config/*.exs`, `application.ex`, `TODO.md` — which is why the two plans are best run **sequentially on one branch**, not in parallel (see the handoff note).
- **Review Focus:** exporter-unset and span-on-failure each have an owning test; endpoint-unreachable is covered by the async batch processor design (no test — it's a property of the library).
