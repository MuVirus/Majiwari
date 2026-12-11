# Task guides

`docs/guides/` serves "I want to accomplish X". Rationale links to
`docs/architecture/`; promises and event tables link to `docs/contract/`.

This template is optional — a suggested shape, not an enforced rule. Use it
when it fits the task; deviate when it does not.

- One task per page; the file name states the task: `client-voice.md`,
  `getting-started.md`.
- A shape that works well:
  1. **适用场景**: when to use it, when not to.
  2. **前置条件**: dependencies, environment, docs to read first.
  3. **完成标准**: what the reader can observe when done. If you cannot write
     this, it is not a task — it belongs in `docs/architecture/`.
  4. **步骤**: numbered steps; code snippets are sketches, real commands and
     paths only. Nanny-level bar: every step states what it does, the exact
     command, and the expected result (成功标志) — a reader must be able to
     tell success from failure without asking anyone.
  5. **常见坑与下一步**: pitfalls stated as 症状 → 原因 → 解决, and which page
     to read next.
- Terms that affect following the steps get a one-sentence explanation at first
  use; background terms link to `docs/reference/glossary.md`.
- Do not copy event tables, status tables, or error codes from
  `docs/contract/`; link to the section instead.
- Link at least one runnable artifact (the reference client `web/app.js`, a
  `cmd/` smoke tool) so the reader can verify the result.

Review questions: can the reader reach the goal by following the steps? Does
every section have content? Is any fact repeated that a link would cover?
