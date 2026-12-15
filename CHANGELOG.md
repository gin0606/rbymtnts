# Changelog

## [Unreleased]

### Changed

- **Breaking (exit code and score):** Mutant `timeout` results are now counted as detected while remaining distinct from `killed` in per-mutation results, counts, `text` diffs, and `json` output:
  - Normal runs now exit `0` when `survived == 0` (even if one or more mutations timed out) and exit `1` only when `survived >= 1`. Baseline timeouts continue to exit `2`.
  - Mutation score in `text` and `json` reports is now `(killed + timeout) / total * 100` instead of `killed / total * 100` (`ignored` remains excluded and 0 active mutations remains `100.00%`).
  - When one or more mutations time out, a warning is written to `stderr` reporting the timeout count and advising re-running with a higher `--timeout` if timeouts are unexpected (never written to `json` `stdout`).
