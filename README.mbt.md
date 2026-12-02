<div align="center">

[中文](README_ZH.md) | **English**

# Majiwari

A MoonBit-native agent orchestration framework for realtime interaction

**Many realtime interaction forms, one orchestration core**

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
- [Design source](#design-source)
- [License](#license)

---

## Goals

Majiwari is an agent orchestration framework written in MoonBit, shipped as
one gateway process. The process exposes one provider-neutral protocol: client
media and text become normalized events, clients negotiate by capability, and
the gateway hands those events to swappable realtime providers and agent
backends. Where media comes from and where it goes is the client's business.

The goal is one orchestration core behind three ways to interact: voice,
audio/video streaming, and sign language. Each has its own capabilities and
events on the wire, and converges into one set of semantic events before the
core. The core is designed as an orchestrator agent: it takes a goal, splits
it into tasks, runs them through sub-agents — an LLM or an ACP agent — and
tracks status and progress while the conversation continues. Only voice works
today; the full shape is on the [roadmap](#roadmap).

---

## Features

- **Realtime voice loop**: PCM16 16 kHz mono up, 24 kHz mono down, one
  WebSocket; VAD and turn detection live in the gateway; barge-in clears
  playback immediately
- **Background agent tasks**: say a task and the realtime model delegates it
  through `delegate_task` to an LLM or ACP backend; the gateway confirms aloud,
  reports progress, and speaks the result in a later turn; the model can query
  or cancel tasks by voice
- **Permission forwarding**: backend operations that need approval surface as
  client events with `allow_once` / `allow_task` / `allow_session` / `deny`
  plus timeouts; decisions are audited
- **Pluggable backends**: `llm`, `acp`, or voice-only `none` — chosen per
  session from `GET /api/backends`, not from config alone
- **Workspace selection**: browse the filesystem and pick the ACP agent's
  working directory per session
- **Operational guards**: session cap and per-session task queues, startup
  self-checks that refuse invalid config instead of half-running, optional
  bearer-token auth

---

## Quick start

### Prerequisites

- MoonBit `0.1.20261104` or newer; make sure `moon version` works
- A DashScope API key — realtime audio and the LLM backend share it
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

- `llm` delegates tasks to an OpenAI-compatible chat model; `acp` runs a real
  agent process in the workspace you pick; `none` is voice-only.
- Backend and workspace are per-session choices made at the handshake;
  changing either means reconnecting.
- Approval requests from the agent appear in the permission panel with four
  decisions; unanswered requests are denied on timeout.

Details: [docs/guides/client-tasks.md](docs/guides/client-tasks.md) and
[docs/design/acp.md](docs/design/acp.md).

### Smoke tools

Three commands verify one upstream path each. They read only process
environment variables (not `config.env`) — inject the key first, then run:

```powershell
Set-Item Env:DASHSCOPE_API_KEY <your-key>
moon run cmd/dashscope-smoke --target native
```

| Command | Verifies |
| --- | --- |
| `cmd/dashscope-smoke` | TLS + auth connect, `session.update`, a text turn, interruption, audio up and down |
| `cmd/dashscope-tools-probe` | The realtime model accepts `tools` and completes a function-call round trip |
| `cmd/llm-smoke` | The LLM backend streams an answer from the OpenAI-compatible endpoint |

They print event types and transcript text only; audio is counted, never
printed, and the key is never printed.

---

## Roadmap

| Status | Direction | Item |
| --- | --- | --- |
| 🚧 | **Core engine** | Realtime voice conversation, task delegation, and the permission flow; the orchestrator agent splits a goal into dependent tasks and routes them to LLM or ACP sub-agents |
| ⬜ | **Multimodal input** | Pictures, text, audio, and other modalities enter the session |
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
| [Glossary](docs/reference/glossary.md) | Every term, in plain words |
| [Gateway contract](docs/contract/) | The only promises a client can rely on |
| [Getting started](docs/guides/getting-started.md) | From clone to first conversation |
| [Voice client](docs/guides/client-voice.md) | Handshake, audio round trip, interruption |
| [Tasks & permissions](docs/guides/client-tasks.md) | `task.updated` lifecycle and permission flow |
| [ACP setup](docs/guides/opencode-acp.md) | Install opencode and run a real agent task |
| [Configuration reference](docs/reference/configuration.md) | Every `MAJIWARI_*` key with its default |
| [Design](docs/design/) | Why it is built this way |
| [ACP wire](docs/design/acp.md) | Agent process, workspace, permissions |
| [DashScope wire](docs/design/dashscope.md) | Verified upstream behavior |
| [Plan](docs/plan/) | Feature roadmap and next steps |

`moonx scripts/check-docs.mbtx` validates links, code fence languages,
decision status lines, and the README pair; it runs in pre-commit and CI.

> `docs/` is Chinese-primary. The root README is a bilingual pair:
> `README.mbt.md` (English, authoritative) and `README_ZH.md` (中文); change
> both in the same commit.

---

## Design source

Architecture and protocol design reference
[`qwen-audio-agent`](https://github.com/QwenAudio/qwen-audio-agent)
(Apache-2.0). Majiwari is a clean-room MoonBit reimplementation and contains
none of its source; derived parts keep `NOTICE` and attribution.

---

## License

Apache-2.0, see [LICENSE](LICENSE).

Copyright © 2026 MuVirus.
