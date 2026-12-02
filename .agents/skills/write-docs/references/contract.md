# Contract promises

`docs/contract/` is the single index of client-facing promises. Follow this
when writing or changing one.

1. State the behavior in the present tense, from the client's point of view.
2. Name the exact endpoint, event, field, or error code. Prefer a table for
   enumerations (events, codes, capabilities).
3. Add a row to the capability table or the relevant table.
4. Fill `Locked by` with a real test path. If no test exists yet, write
   `pending: <phase>` and do not describe the behavior as stable anywhere
   else.
5. Add or update the test in the same change if the code exists.
6. Version bumps, breaking changes, and capability IDs follow the protocol
   change rules in `AGENTS.md`.

Contract style: one claim per sentence; avoid "should", "will", "maybe". No
provider names or raw provider fields. One concrete JSON example per message
family, not per field. No text screenshots or generated API dumps.

A promise without a test is a bug in the doc.

## Checklist

- [ ] Every "must" maps to code or a test.
- [ ] No roadmap language in the contract.
- [ ] A behavior change updated the contract in the same commit.
- [ ] A new capability appears in both the table and `GET /api/health`.
- [ ] `docs/README.md` still points to the right entry pages.
