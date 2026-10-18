@AGENTS.md

## Working on this repo with Claude Code

- Build and verify with `make` targets; after UI changes run the relevant
  `scripts/e2e/*.txt` scenario (`make harness && scripts/e2e/run.sh <file>`) and
  look at the screenshots it writes, rather than assuming the change looks right.
- Quit the running app before launching a new build (`make run` does this).
- Keep AGENTS.md current: record new decisions, traps and owner requests there.
