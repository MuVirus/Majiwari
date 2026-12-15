# Majiwari — Agent Operating Guide

Majiwari is a MoonBit-native agent orchestration framework that runs as a
gateway. Three interaction modes are in scope: realtime voice (implemented),
realtime audio/video streaming, and sign language. Voice and video share one
session and event model; sign language is a semantic channel, not a third
media stream. The current focus is realtime audio; video stays out until its
ADR is accepted.

It is a clean-room reimplementation inspired by `qwen-audio-agent`
(Apache-2.0; see [sources](docs/reference/sources.md)). The reference
project is a design source, never a dependency.

This file is the project's operating contract for humans and agents. Read it
before changing code. Load a skill only when the task matches one of the
triggers in [Skills](#skills).

## Current phase

**Core engine hardening.** The realtime audio loop, task delegation, and the
permission flow work end to end locally; the feature status and the ordered
next steps live in `docs/plan/roadmap.md` (feature-oriented, engine first).

`livesched/` (`MuVirus/livesched`) is the module of the session kernel — the
live scheduling kernel for in-session tasks. It is designed toward the
orchestrator agent role: the realtime model decides to delegate, and livesched
queues, executes, tracks task status and context, arbitrates permissions, and
schedules announcements. Model inference and tool execution stay upstream —
livesched is a scheduler, never an agent runtime.

The three modes are not three pipelines. Voice and video are media on one
session and event model. Sign language is a semantic channel: video frames in,
timestamped text or sign glosses out, as one more adapter behind a port
declared in `ports/`. It gets no `video/` package and no dedicated wire type;
its output joins the same normalized semantic events as speech transcripts, so
livesched never learns where a sentence came from.

Out of scope until a real need appears: desktop shell, mobile, native
AEC/NS/AGC, multi-tenant auth, plugin marketplace, packaging and
distribution. Video capture, encoding, transport, and rendering start only
after a transport/codec ADR is accepted. Do not add these speculatively.

## Architecture boundaries

The workspace root `moon.work` lists every layer as a separate MoonBit module;
each module owns its own `moon.mod`. The table names the module (and its
directory) plus its only allowed dependency edges — a violation is now a
compile error, not a convention.

| Module (directory) | Owns | May depend on |
| --- | --- | --- |
| `MuVirus/protocol` (`protocol/`) | Wire types, JSON codec, version and capability constants | core only |
| `MuVirus/ports` (`ports/`) | Traits that connect `gateway/` to providers and backends, and the `ApplicationProfile` seam between the framework and the application layer | `MuVirus/protocol` |
| `MuVirus/assembly` (`assembly/`) | Capability composition and assembly decisions for realtime voice sessions | `MuVirus/ports` |
| `MuVirus/client` (`client/`) | Portable client core: northbound event view, outbound envelopes, `ClientState` reducer, `Transport` trait. Consumed by `web/` and future desktop shells | `MuVirus/protocol` only |
| `MuVirus/gateway` (`gateway/`) | HTTP/WS transport: HTTP routes, WebSocket accept, `WebSocketNorthbound` adapter | `MuVirus/protocol`, `MuVirus/ports`, `MuVirus/session` |
| `MuVirus/session` (`session/`) | Transport-free logical session core: `session.hello` handshake, session pumps, task wiring, in-process northbound channel. No socket, HTTP, or WebSocket | `MuVirus/protocol`, `MuVirus/ports`, `MuVirus/livesched`, `MuVirus/presentation` |
| `MuVirus/presentation` (`presentation/`) | Single outbound presentation layer: output arbitration, built-in realtime output part, and internal-output-to-wire mapping | `MuVirus/ports`, `MuVirus/protocol` |
| `MuVirus/livesched` (`livesched/`) | In-session realtime task scheduling: task lifecycle, permission arbitration, announcement scheduling | `MuVirus/protocol`, `MuVirus/ports` |
| `MuVirus/app` (`app/`) | Application layer: persona, tool surface, and wording. The only module that decides what a tool is called and how a result reads | `MuVirus/ports` |
| `MuVirus/planner` (`planner/`) | Planner port implementation: `submit_plan` normalization and `replan` | `MuVirus/protocol`, `MuVirus/ports` |
| `MuVirus/asr` (`asr/`) | Streaming speech-recognition adapters behind `AsrPort` | `MuVirus/ports` |
| `MuVirus/tts` (`tts/`) | Streaming speech-synthesis adapters behind `TtsPort` | `MuVirus/ports` |
| `MuVirus/outputs` (`outputs/`) | Pluggable output parts behind `OutputPort`: TTS wrapper over `TtsPort` and text/subtitle part | `MuVirus/ports` |
| `MuVirus/realtime` (`realtime/`) | Provider adapters (DashScope, OpenAI, Gemini, …) | `MuVirus/protocol`, `MuVirus/ports` |
| `MuVirus/segmented` (`segmented/`) | Segmented voice provider: ASR → text model → TTS orchestration behind `RealtimeProvider` | `MuVirus/protocol`, `MuVirus/ports`, `MuVirus/presentation`, `MuVirus/outputs` |
| `MuVirus/llm` (`llm/`) | Vendor-neutral OpenAI-compatible chat-completions adapter for the text planner | `MuVirus/ports` + core async HTTP |
| `MuVirus/acp` (`acp/`) | ACP client fork: framing, methods, permissions, spawn | core + `moonbitlang/async`; only `MuVirus/backend` may depend on it |
| `MuVirus/backend` (`backend/`) | Agent backends behind `BackendPort` (ACP) | `MuVirus/protocol`, `MuVirus/ports`, `MuVirus/acp` |
| `audio/` (planned, no module) | Capture, playback, resampling | core only |
| `MuVirus/config` (`config/`) | Config directory discovery, dotenv parsing, limit parsing | core only |
| `MuVirus/web` (`web/`) | Browser client compiled from MoonBit to generated JS | `moonbit-community/rabbita` |
| `MuVirus/cmd` (`cmd/`) | Executables and wiring | anything above |
| `MuVirus/doccheck` (`doccheck/`) | Documentation checks that need the MoonBit toolchain: Mermaid diagram parsing | `moonbit-community/mermaid` (vendored), `moonbitlang/x` |
| `moonbit-community/mermaid` (`vendor/moonbit-community/mermaid/`) | Vendored Mermaid port; a build dependency of `doccheck`, not a Majiwari layer | core + `moonbitlang/x`, `moonbit-community/yaml`, `moonbit-community/elk`, `moonbitlang/async` |

Dependencies point downward. `protocol/` must not import a transport, a
provider, or a backend. `gateway/` and `realtime/` are siblings: they never
import each other, only `ports/`. `cmd/` contains wiring only; no business
logic.

The framework sits below the application layer. `ports/` declares the
`ApplicationProfile` trait; `app/` implements it; `cmd/` injects the
implementation. The framework never imports `app/`: a tool's name, its
description, the wording of an acceptance and the system prompt are product
surface, and they are decided above the framework, never inside it.

Async: use core `async` by default. `moonbitlang/async` is allowed only inside `acp/` (the ACP client fork) and only when unavoidable; its types and scheduling must not cross that module's boundary, and neither runtime may nest the other's task groups. See [0007](docs/decisions/0007-acp-client-fork.md).

Audio and video share one session and event model. There is no `video/` package;
do not add one or pull in a codec dependency before the video ADR is accepted.

Capture and playback are client concerns. A session takes media from any source
— microphone, file, or another stream — and the gateway assumes neither a
browser nor a single sink; it never resamples implicitly.

### Invariants

1. **The wire is provider-neutral.** Provider JSON stops at the adapter. Only
   normalized events cross into `gateway/` and out to clients.
2. **Each session owns its own upstream connections.** A session may hold more
   than one — provider, ASR, text model, TTS, backend — and never shares them
   across sessions or clients. Reconnect creates a new upstream session.
3. **Capabilities are negotiated, not assumed.** Clients branch on capability
   IDs, never on product version strings.
4. **Media formats are explicit.** Audio events name sample rate, channels,
   encoding, and chunk duration; video events will name codec, resolution, and
   frame rate. Never infer them.
5. **Secrets never reach logs, fixtures, or the wire.** Redact
   `Authorization`, API keys, and full audio payloads.
6. **Every public promise has a test.** A behavior that cannot be tested is
   either not contract or not done.
7. **Modalities converge before livesched and diverge after it.** Wire events
   stay distinguishable by capability and source, but livesched consumes one
   kind of semantic event — transcript, image, or sign text — each with its
   own timestamps and confidence, and emits only semantic content, never audio
   or a wire event. Presentation is chosen outside livesched. No modality gets
   a private orchestration or output path.

## Build and verify

Run from the workspace root. `moon.work` lists all member modules; each layer
has its own `moon.mod` and dependency edges.

```sh
moon work sync                 # sync member dependency versions
moon check --target native     # type check every module
moon test --target native      # unit and contract tests
moon fmt                       # format
moon info                      # refresh .mbti interfaces
moon run cmd/main              # run the gateway (cmd module)
moonx scripts/check-docs.mbtx  # docs checks (links, fences, decisions, README pair)
moon run doccheck              # mermaid diagram syntax check (MoonBit, vendored parser)
```

The browser client is built separately; its JS is generated, never authored:

```sh
cd web && warren build --browser-entry main \
  && moon run --build-only --target js --release worklet \
  && cp ../_build/js/release/build/MuVirus/web/worklet/worklet.js dist/pcm-worklet.js
```

Use `--target wasm` only for packages that are intentionally portable
(`protocol/`). The browser client (`web/`) targets JS via Rabbita; audio and
sockets are native-first.

### Definition of done

A change is done only when all of these hold:

- `moon check --target native` and `moon test --target native` pass.
- `moon info && moon fmt` leaves no unexpected diff; review `.mbti` changes.
- New behavior has a test, or `docs/contract/` marks the promise `pending`
  with a follow-up issue.
- Public protocol changes update `docs/contract/` and bump the version.
- A change that alters public API, config keys, or user-visible behavior
  updates the affected docs and states it with a `Doc impact:` line in the
  commit body.
- `moonx scripts/check-docs.mbtx` passes.
- `moon run doccheck` passes when a page adds or changes a
  diagram.
- No new dependency without a pinned version and a one-line reason in the PR
  or an ADR under `docs/decisions/`.
- No secrets, tokens, or real user audio in the diff.

## Documentation rules

- `docs/contract/` is the single index of northbound promises. Every
  promise names its locking test in a `Locked by` column. A `pending`
  promise must name the follow-up work that will lock it, and stay rare.
- Docs layout: `docs/` root holds only the entry pair — `README.md` (human
  map) and `AGENTS.md` (agent rules). Everything else lives in a
  subdirectory: `docs/contract/` (northbound promises — the single index),
  `docs/architecture/` (how the system is built: layers, session, scheduling,
  upstream), `docs/measured/` (verified upstream wire facts: dashscope, acp),
  `docs/guides/` (steps for one task), `docs/reference/` (look-up tables:
  configuration keys and `glossary.md` — the only place a term is defined),
  `docs/decisions/` (why it was decided), `docs/plan/` (what is next). No
  registration index files; `moonx scripts/check-docs.mbtx` guards against dead
  links, untagged code fences, broken decision status lines, and README-pair
  drift.
- `docs/architecture/` holds architecture only — no concrete interfaces, field
  lists or endpoint shapes. `docs/measured/` holds what a live connection
  actually returned, and is where the next adapter looks before writing code.
- Read `docs/architecture/` before changing any module: it is the map of who
  calls whom and where each boundary sits. A change that cannot be placed in
  that map is a change in the wrong layer.
- Architecture diagrams are Mermaid in ` ```mermaid ` fences (`flowchart`,
  `sequenceDiagram`, `stateDiagram-v2`), never hand-drawn ASCII: GitHub
  renders them, and `moon run doccheck` parses them. Quote every
  node label; write no escaped quotes inside one.
- One fact has one authoritative page; restate nothing, link instead. A new
  term is registered in `docs/reference/glossary.md` before it is used.
- Docs describe current behavior. Intentions belong in `docs/plan/`.
- One page answers one question. Prefer editing an existing page over adding a
  new one.
- Never write "below" or "as above"; link to the target instead.
- Do not put per-page change logs, repeated task lists, or agent-facing rules
  in `docs/`; those belong in `.agents/skills/` and `AGENTS.md`.
- `docs/` is Chinese-primary while the project has no external users. The root
  README is the exception: it is a bilingual pair — `README.md` (English,
  authoritative) with `README_ZH.md` (中文) — and both change in the same
  commit. Do not maintain other bilingual parity for its own sake.
- Do not add a docs site (VitePress, etc.) until `docs/` exceeds roughly 20
  pages or versioned/i18n publishing becomes a real requirement. Markdown plus
  contract tests is enough before that.

## Protocol change rules

While 0.x, the version is a compatibility signal, not a maturity score: patch
means an internal fix with no wire change; minor means any client-visible
change, including a breaking removal, with the migration documented in
`docs/contract/`. Keep old clients working where possible by adding a
capability ID and degrading on unknown capabilities. Major is reserved for
declaring a stable 1.0.

1. Read `docs/contract/` and decide: internal fix or client-visible change.
2. Internal fix → bump patch. Client-visible change → bump minor and document
   the migration in `docs/contract/`; do not bump major before 1.0. Add a
   capability ID when the feature is client-visible, and keep old clients
   working where possible.
3. Update the MoonBit types, the client SDK/types, and the contract in the same
   change. They must never drift.
4. Add a round-trip or golden-schema test and fill in `Locked by`.
5. Unknown event types must be ignored, not fatal. Unknown capabilities must
   degrade, not crash.

## Skills

Project skills live in `.agents/skills/<id>/SKILL.md`. Load one with the
`skill` tool by ID. Do not load all of them. `SKILL.md` is English;
`SKILL_ZH.md` is an optional strict Chinese translation kept in sync.

| Skill | Load when |
| --- | --- |
| `gateway-protocol` | Adding or changing a WS event, capability, error code, or handshake |
| `realtime-provider` | Adding a realtime audio/video provider or changing provider event mapping |
| `write-docs` | Writing or updating `docs/` or the root README, or changing promised behavior |

## Reference project

`qwen-audio-agent` is read-only reference material; see
[sources](docs/reference/sources.md). When porting a design, record the
source path in the commit or ADR. Preserve the Apache-2.0 `NOTICE` and
attribution when code is derived rather than reimplemented.
