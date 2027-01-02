# Contributing to Cypress / Playwright on Rails

Thank you for contributing! This guide covers local development setup, code
quality checks, and Git hooks.

## Local Development Setup

```bash
bundle install
bundle exec rake ci
```

Useful Rake tasks:

- `bundle exec rake` (or `bundle exec rspec`) — run the gem RSpec suite under `spec/` (excludes `specs_e2e/`)
- `bundle exec rake lint` — run RuboCop
- `bundle exec rake lint:fix` — auto-fix RuboCop offenses
- `bundle exec rake check_newlines` — verify tracked text files end with a trailing newline
- `bundle exec rake fix_newlines` — append missing trailing newlines
- `bundle exec rake ci` — run all three checks together (specs, RuboCop, and trailing newlines)

## Git Hooks (Lefthook)

This repository uses [Lefthook](https://github.com/evilmartians/lefthook) to
manage local Git hooks (`lefthook.yml`). Lefthook is intentionally not listed as
a gem dependency so `cypress-on-rails` stays lightweight across all supported
Ruby versions.

### Installation

Install the Lefthook binary once on your machine using Homebrew or RubyGems:

```bash
brew install lefthook
# or
gem install lefthook
```

Then install the repository hooks in your clone:

```bash
lefthook install
```

If you previously installed the legacy `./bin/install-hooks` pre-commit hook,
`lefthook install` renames it to `.git/hooks/pre-commit.old`. You can safely
remove that backup file after migrating.

### What the Hooks Run

**`pre-commit` (parallel, staged files only):**

- **RuboCop**: runs `bundle exec rubocop --force-exclusion --display-cop-names`
  on staged Ruby files (`*.rb`, `*.rake`, `*.gemspec`, `*.ru`, `Gemfile`,
  `Rakefile`).
- **Trailing newlines**: runs `script/check_staged_newlines.rb` using the same
  `NewlineChecker` rules as `bundle exec rake check_newlines` and
  `bundle exec rake fix_newlines`.

**`pre-push` (parallel):**

- **RSpec**: runs `bundle exec rspec` (the fast gem spec suite under `spec/`,
  excluding `specs_e2e/`).
- **Lint & newlines**: runs `bundle exec rake lint check_newlines` across the
  repository.

### Running, Bypassing, and Uninstalling Hooks

```bash
# Run hooks manually
lefthook run pre-commit
lefthook run pre-push

# Temporarily skip hooks
git commit --no-verify
git push --no-verify
# or disable Lefthook for a single command:
LEFTHOOK=0 git commit -m "..."

# Remove installed Git hooks
lefthook uninstall
```

CI independently runs RuboCop, trailing-newline checks, and the full Ruby/Rails
test matrix regardless of local hook bypasses.
