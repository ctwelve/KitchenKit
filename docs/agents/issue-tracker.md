<!--
SPDX-FileCopyrightText: 2026 Matt Pocock
SPDX-FileCopyrightText: 2026 the Kitchen Memory contributors
SPDX-License-Identifier: MIT
Adapted from https://github.com/mattpocock/skills. See MATT-POCOCK-LICENSE.
-->

# GitHub issue tracker

Use `gh` for issues and specs in `ctwelve/KitchenKit`. Verify the target
with `gh repo view --json nameWithOwner` before filing. Pass
`--repo ctwelve/KitchenKit` when working outside the package checkout.
Link related KitchenMemory issues for changes spanning both repositories.

## Operations

- Publish with `gh issue create --title "..." --body-file <file>`.
- Fetch a ticket with `gh issue view <number> --comments`.
- List open work with `gh issue list --state open`.
- Comment with `gh issue comment <number> --body-file <file>`.
- Use `gh issue edit <number>` with `--add-label` or `--remove-label`.
- Post the resolution before using `gh issue close <number>`.

## Pull requests as a triage surface

PRs as a request surface: no.

Issues and pull requests share a number space. Resolve ambiguous references
before acting.

## Wayfinding

Use a `wayfinder:map` issue with Notes, Decisions-so-far and Fog sections.
Use `--parent` for sub-issues and `--blocked-by` for dependencies on creation.
If unavailable, use a task list on the map and `Part of` and `Blocked by`
references on each child. Choose the first open, unassigned child in map
order with no open blockers. Assign it to the driving developer when claimed.
Record the resolution on the child and link it from the map.
