# Working in fes-amiga

The shared rulebook is
[AGENTS.md in fes-system/fes](https://github.com/fes-system/fes/blob/main/AGENTS.md#pr-workflow-lanes-merge-gate-review-stacks-hil-ops):
lanes, merge gate, review, stacks and merge authority. It applies here, with
the differences below. PRs go into `main`. How fes builds this repository:
[native core repositories](https://github.com/fes-system/fes/blob/main/docs/native-core-repos.md).

## Handing a PR to Lander

Finish the `@codex review` cycle, mark the PR ready, add `lane:lander`, and
comment what was tested and what is left. Lander then reviews, tests and merges
it, the same as in fes. `lane:deano` keeps Lander off a PR.

## Merge gate here

- **CI:** there is none yet: `core-ci.yml` needs `fes/core.toml`. Until it
  exists, the PR lists its test commands and their results, and Lander runs
  them on the exact head. All passing counts as green here, in place of the
  shared gate's CI check.
- **HIL:** not owed on the PR. It is owed at the pin, where the nightly runs
  the core on a kit.

Never commit Kickstart or Workbench images.
