# CLAUDE.md

@AGENTS.md

Tool-specific pointer for Claude Code in this repository.

## Source of Truth

[`AGENTS.md`](AGENTS.md) is the canonical guide for this repository:

- Shaka workflow seams, outside-contribution boundaries, and review/merge rules
- Repository layout and generator-template synchronization rules
- Unit spec, E2E example app, RuboCop, and trailing-newline commands
- Changelog format and release process pointers

If this file conflicts with `AGENTS.md`, follow `AGENTS.md`.

## Pointers

- Canonical domain vocabulary and branding: [`CONTEXT.md`](CONTEXT.md)
- Host Rails app user guide for coding agents: [`AGENTS_USER_GUIDE.md`](AGENTS_USER_GUIDE.md) and [`llms.txt`](llms.txt)
- Pre-push local CI gate: `.agents/shaka/bin/validate` (`bundle exec rake ci`)
- Claude Code changelog command: `.claude/commands/update-changelog.md` (`/update-changelog`)
