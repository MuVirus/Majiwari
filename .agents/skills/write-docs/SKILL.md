---
name: write-docs
description: Write or update docs/ or the root README, including when promised behavior changes
---

# Writing docs

Before writing, ask: would reading the code be faster? If yes, link instead of
copying.

## Workflow

1. Pick the page from the layout in `docs/AGENTS.md`; keep one page to one question.
2. Write it with the reference for that type, below.
3. Using a term the glossary does not define yet? Add it to
   `docs/reference/glossary.md` in the same change — one plain-language
   sentence plus a link to the authoritative page.

## By document type

- Root README (`README.md` + `README_ZH.md`): [`references/readme.md`](references/readme.md)
- Promises in `docs/contract/`: [`references/contract.md`](references/contract.md)
- Pages in `docs/architecture/`: [`references/architecture.md`](references/architecture.md)
- Measured upstream facts in `docs/measured/`: [`references/measured.md`](references/measured.md)
- Guides in `docs/guides/`: [`references/guide.md`](references/guide.md)

References stay English-only; a rule for one page kind belongs in its
reference, not here.

## Links

General documentation rules live in the root `AGENTS.md` under "Documentation rules"; apply them here too.

## Pointer chains

When a page's lead line is mostly see-also pointers, keep one summary sentence
and put each pointer on its own bullet line:

```markdown
The gateway owns no audio buffers; clients capture and play back.

Further reading:

- Glossary: [../reference/glossary.md](../reference/glossary.md)
- Contract: [../contract/](../contract/)
```

Never chain `see X; promised in Y; status in Z` into one sentence. A single
reference inside body prose stays inline.
