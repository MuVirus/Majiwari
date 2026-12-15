<div align="center">

[中文](README_ZH.md) | **English**

# Majiwari

A MoonBit-native agent orchestration framework for realtime interaction

**Many realtime interaction forms, one livesched core**

</div>

## Contents

- [Goals](#goals)
- [Features](#features)
- [Quick start](#quick-start)
  - [Prerequisites](#prerequisites)
  - [Run](#run)
- [Usage](#usage)
  - [Browser client](#browser-client)
  - [Backends and permissions](#backends-and-permissions)
  - [Smoke tools](#smoke-tools)
- [Roadmap](#roadmap)
- [Documentation](#documentation)
- [Design sources](#design-sources)
- [License](#license)

---

## Goals

Majiwari is an agent orchestration framework written in MoonBit, shipped as
one gateway process. The process exposes one provider-neutral protocol: client
media and text become normalized events, clients negotiate by capability, and
the gateway hands those events to swappable realtime providers and agent
backends. Where media comes from and where it goes is the client's business.

The goal is one live scheduling core, `livesched`, behind several ways to
interact: text, voice, image, audio/video streaming, and sign language. Each
has its own capabilities and events on the wire, and converges into one set of
semantic events before it. The core is designed toward the orchestrator agent
role: it takes a goal, splits it into tasks, runs them through ACP sub-agents,
and tracks status and progress while the conversation continues. Text and
voice work today; the full shape is on the
[roadmap](#roadmap).

---

## Features

- **Realtime voice loop**: PCM16 16 kHz mono up, 24 kHz mono down, one
  WebSocket; server-side VAD and turn detection; barge-in clears
  playback immediately
- **Selectable voice pipeline**: a streaming ASR → text model → TTS
  segmented pipeline by default when its parts assemble, falling back to the
  pass-through realtime model otherwise; `VOICE_PIPELINE` selects the
  pipeline (`auto` prefers segmented, `realtime` / `segmented` force a path)
- **Background agent tasks**: say a task and the realtime model delegates it
  through `delegate_task` to an ACP backend; the gateway confirms aloud,
  reports progress, and speaks the result in a later turn; the model can query
  or cancel tasks by voice
- **Permission forwarding**: backend operations that need approval surface as
  client events with `allow_once` / `allow_task` / `allow_session` / `deny`
  plus timeouts; decisions are audited
- **Pluggable backends**: `acp` or voice-only `none` — chosen per session from
  `GET /api/backends`, not from config alone; the default is `acp` and falls
  back to `none` when no agent is available
- **Workspace selection**: browse the filesystem and pick the ACP agent's
  working directory per session
- **Operational guards**: session cap and per-session task queues, startup
  self-checks that refuse invalid config instead of half-running, optional
  bearer-token auth

---

## Quick start

### Prerequisites

- MoonBit `0.1.20261104` or newer; make sure `moon version` works
- A DashScope API key for realtime audio
- Optional: an ACP agent CLI such as `opencode` on `PATH`; without it the
  `acp` backend is simply absent

### Run

From a clone:

```sh
git clone https://github.com/MuVirus/Majiwari.git
cd Majiwari
moon check --target native
moon test --target native

# Windows PowerShell: Copy-Item .majiwari\config.example.env .majiwari\config.env
cp .majiwari/config.example.env .majiwari/config.env   # fill in DASHSCOPE_API_KEY
moon run cmd/main --target native
```

Then open <http://127.0.0.1:8787/>, click **开始** (Start), and grant
microphone access. Browsers only grant the microphone on `https` or
`127.0.0.1`.

Every config key, its default, and the refuse-to-start conditions:
[docs/reference/configuration.md](docs/reference/configuration.md).

---

## Usage

### Browser client

The page offers start/stop, a backend dropdown, a workspace browse dialog for
ACP, an interrupt button, and a permission panel. It streams 16 kHz PCM from
the microphone and plays 24 kHz PCM deltas in order. The reference client
under `web/` is not part of the contract; it demonstrates every client
behavior in [docs/guides/](docs/guides/).

### Backends and permissions

- `acp` runs a real agent process in the workspace you pick; `none` is
  voice-only. The default is `acp` and degrades to `none` without an agent.
- Backend and workspace are per-session choices made at the handshake;
  changing either means reconnecting.
- Approval requests from the agent appear in the permission panel with four
  decisions; unanswered requests are denied on timeout.

Details: [docs/guides/client-tasks.md](docs/guides/client-tasks.md) and
[docs/measured/acp.md](docs/measured/acp.md).

### Smoke tools

Two commands verify one upstream path each, and a third smoke program exercises
the segmented voice pipeline. They read only process environment variables
(not `config.env`) — inject the key first, then run:

```powershell
Set-Item Env:DASHSCOPE_API_KEY <your-key>
moon run cmd/dashscope-smoke --target native
```

| Command | Verifies |
| --- | --- |
| `cmd/dashscope-smoke` | TLS + auth connect, `session.update`, a text turn, interruption, audio up and down |
| `cmd/dashscope-tools-probe` | The realtime model accepts `tools` and completes a function-call round trip |
| `cmd/segmented-smoke` | LLM streaming, TTS, ASR, and the full ASR → LLM → TTS segmented round trip |

They print event types and transcript text only; audio is counted, never
printed, and the key is never printed.

---

## Roadmap

| Status | Direction | Item |
| --- | --- | --- |
| 🚧 | **Core engine** | Realtime voice conversation, task delegation, and the permission flow in `livesched`; the orchestrator agent role is to split a goal into dependent tasks and route them to ACP sub-agents |
| ⬜ | **Image input** | Clients send pictures into the session and the model can see and answer |
| ⬜ | **Realtime video stream** | Picture and sound share one session; the model watches and listens at once |
| ⬜ | **Sign language recognition** | Sign at the camera; it becomes timestamped text and joins the conversation like speech |
| ⬜ | **Native audio preprocessing (AEC/NS/AGC)** | No howl and no false barge-in on speaker output |

✅ Done (feature complete, still maintained)　🚧 In progress　⬜ Not started

Full roadmap: [docs/plan/roadmap.md](docs/plan/roadmap.md).

---

## Documentation

| Document | Description |
| --- | --- |
| [Docs index](docs/README.md) | Reading paths and doc map |
| [Getting started](docs/guides/getting-started.md) | From clone to first conversation |
| [Gateway contract](docs/contract/) | The only promises a client can rely on |
| [Architecture](docs/architecture/) | How it is built: layers, one session, scheduling, upstream |
| [Measured facts](docs/measured/) | What a live upstream connection actually returned |
| [Glossary](docs/reference/glossary.md) | Every term, in plain words |
| [Configuration reference](docs/reference/configuration.md) | Every `MAJIWARI_*` key with its default |
| [Plan](docs/plan/) | Feature roadmap and next steps |

`moonx scripts/check-docs.mbtx` validates links, code fence languages,
decision status lines, and the README pair; it runs in pre-commit and CI.
`moon run doccheck` parses every Mermaid diagram in the docs and
fails on a broken one.

> `docs/` is Chinese-primary. The root README is a bilingual pair:
> `README.md` (English) and `README_ZH.md` (中文); change both in the same
> commit.

---

## Design sources

See [docs/reference/sources.md](docs/reference/sources.md).

---

## License

Apache-2.0, see [LICENSE](LICENSE).

Copyright © 2026 MuVirus.
