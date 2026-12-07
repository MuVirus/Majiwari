# Design pages

`docs/design/` holds why the system is built this way and verified wire
behavior. Two page kinds:

- **Narrative** (`README.md`, `architecture.md`, `workflows.md`, `realtime.md`,
  `backend.md`):
  design decisions and their reasons. Each section answers one "why", in a few
  sentences; a decision with an ADR links to `docs/decisions/` instead of
  re-arguing it.
- **Wire reference** (`dashscope.md`, `acp.md`, `llm.md`, one page per
  upstream): verified wire facts — connect/session setup, event-to-normalized
  mapping tables, interrupt/cancel semantics, and known limitations.

## 页面骨架以 [docs/design/AGENTS.md](../../../../docs/design/AGENTS.md) 为准，本文件不复制模板。

Sequence diagrams use `text` fences, name the parties on their own lines, and
show one workflow per diagram; the arrow labels stay provider-neutral and raw
upstream events appear only in wire pages.

## Rules

- Verified only. Wire facts come from a live connection (see the
  `realtime-provider` skill); never infer them from provider docs or the
  reference project alone. When upstream behavior changes, re-verify and
  update the page in the same change. Flow and lifecycle narratives must
  match the code paths they describe (`gateway/server.mbt`, adapter files)
  and the tests that lock them; never document a mechanism the code no
  longer has.
- Current behavior only, present tense — a target design or planned milestone
  goes to `docs/plan/`. The boundary is defined in
  [docs/design/AGENTS.md](../../../../docs/design/AGENTS.md); do not describe
  behavior the code does not have yet.
- Provider wire detail lives here and stays here: a wire page may quote raw
  provider JSON, but `docs/contract/` stays provider-neutral, and guides link
  here instead of copying tables.
- No secrets: examples use placeholder values — never keys, tokens, URLs
  with query tokens, or captures of real sessions.
- `README.md` is the map of the directory: a new page is linked from it in
  the same change; there is no other registration.
- Terms link to `docs/reference/glossary.md`; config keys link to
  `docs/reference/configuration.md`.

## Checklist

- [ ] Every claim is present-tense current behavior; no roadmap language.
- [ ] Wire facts were verified against a live connection; the mapping table
      names both sides (provider event → normalized event).
- [ ] Known limitations are stated (omit the section only when there are
      none).
- [ ] No copied contract or configuration tables — links instead.
- [ ] No secrets or real-session captures in examples.
- [ ] The page is linked from `docs/design/README.md`.
- [ ] Relative links and anchors resolve; code fences are tagged
      (`check-docs` verifies).
- [ ] New terms registered in `docs/reference/glossary.md`.
