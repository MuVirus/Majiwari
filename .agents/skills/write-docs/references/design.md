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

## Standard skeleton

Every design page opens with one paragraph that names the single question it
answers and links to where the rest lives (wire pages, contract, glossary,
configuration). After that, follow the skeleton for its kind — do not invent a
new section order per page.

Narrative page:

```markdown
# <主题>：<为什么这样建>
一段话：本页回答什么；wire 事实、契约、配置分别链接到哪。
## <一个决定>        ← 每节回答一个「为什么」，几句话说清
## 已知限制          ← 当前真实存在的取舍；没有就省略
```

Wire reference page:

```markdown
# <上游名>
一段话：本页只回答 wire 行为是什么；设计理由链接到 narrative 页。
验证环境：<工具与协议版本、MoonBit 版本、验证程序>
## 启动/连接与会话    ← 帧序列 + 每个请求的超时
## 事件映射          ← 双侧命名表格（上游事件 → 归一化事件）
## 权限/取消/打断（如适用）
## 已知限制
## 测试              ← 行为 → 锁定测试文件
```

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
- Current behavior only, present tense. Intentions go to `docs/plan/`.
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
