# Analysis evidence discipline

Applies to every comparison, audit, capability assessment, review
narrative, or "does the system do X" question — about this codebase or
a third party's. Ordinary conversation and mechanical pipeline steps
are out of scope; any deliverable that makes claims is in scope.

1. **Evidence before claims.** Every factual claim must be verifiable
   from something read in THIS session — a file, a command output, a
   fetched source — and cited as file:line or URL. CLAUDE.md, memory,
   and READMEs are indexes, not evidence: they describe intent, not
   implementation.
2. **Absence requires a search.** Never claim a capability is missing
   without a grep/read of the relevant code in this session. Name what
   was searched. "I didn't see it" is not "it isn't there."
3. **Comparisons read both sides at the same depth.** Comparing one
   side's implementation against the other side's README is a category
   error — read the actual source on both sides, or state explicitly
   that the analysis is doc-level only.
4. **Unverified claims are labeled as such** in the output, never
   smoothed into confident prose.

**Why:** Added 2026-08-25 after a comparative analysis in
career-command-center claimed two capabilities were missing that
existed in the code (`.claude/commands/design.md` Steps 8-9,
`tools/validate-document.sh`). The claims came from memory and index
files instead of reading the code. The rule removes the option of
answering from recall: a claim without a citation is visibly
unverified, so the failure class is catchable by asking "where does it
say that?" — even in systems the reader does not know.
