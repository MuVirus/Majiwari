---
name: write-docs
description: Write or update docs/ or the root README, including when promised behavior changes
---

# Writing docs

Before writing, ask: would reading the code be faster? If yes, link instead of
copying.

## Workflow

1. Pick the page from the layout in `docs/AGENTS.md`, and say in its opening
   paragraph which question it answers.
2. Write it with the reference for that type, below.
3. Using a term the glossary does not define yet? Add it to
   `docs/reference/glossary.md` in the same change — one plain-language
   sentence plus a link to the authoritative page.

## By document type

- Root README (`README.mbt.md` + `README_ZH.md`): [`references/readme.md`](references/readme.md)
- Promises in `docs/contract/`: [`references/contract.md`](references/contract.md)
- Pages in `docs/design/`: [`references/design.md`](references/design.md)
- Guides in `docs/guides/`: [`references/guide.md`](references/guide.md)

References stay English-only; a rule for one page kind belongs in its
reference, not here.

## Links

- Never write "below" or "as above"; link to the target instead.
- Do not create bilingual copies such as `foo.zh.md`; the root README pair is
  the only exception.
- No per-page change logs in `docs/`, and no repeated tasks or agent rules
  there either — those belong in `.agents/skills/` and `AGENTS.md`.

## Pointer chains

When a page's lead line is mostly see-also pointers, keep one summary sentence
and put each pointer on its own bullet line:

```markdown
This page answers X. Further reading:

- Glossary: [../reference/glossary.md](../reference/glossary.md)
- Contract: [../contract/](../contract/)
```

Never chain `see X; promised in Y; status in Z` into one sentence. A single
reference inside body prose stays inline.
