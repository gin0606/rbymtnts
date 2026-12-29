# Changelog

## [Unreleased]

### Added

- ERB templates: the Ruby in `.erb` files is mutated, but not the HTML around it. Two new default mutators work only there: `erb_output_removal` empties a `<%= %>`, and `erb_block_body` removes what is between the tags of a block. `string_literal` and `string_interpolation` leave out the strings of `class` and `style` values there. `rbymtnts:` directives can be written in `<%# %>`.
- `test_commands` configuration: rules that choose the test command by source file, so a single run can test each file with only its relevant tests. Baselines and automatic timeouts are determined per command, and `json` / `jsonl` output lists the commands under `test_commands`.
- `rails_validation_removal`, `rails_validation_option`, `rails_callback_removal`, and `rails_callback_option` now also target classes that include ActiveModel modules, such as form objects with `include ActiveModel::Model`. Only the validations and callbacks provided by the included modules are mutated. `symbol_literal` no longer mutates the attribute and method names in those declarations.
- `rails_normalizes_removal` now also targets classes that include `ActiveModel::Attributes::Normalization`. `symbol_literal` no longer mutates the attribute names of `normalizes` in those classes, nor the attribute name of `attribute` in classes that include `ActiveModel::Attributes`.

### Changed

- **Breaking (default targets):** Runs without paths, directories given as paths, and `--base` / `--uncommitted` now include `**/*.erb` as well as `**/*.rb`. To leave templates out, add `"**/*.erb"` to `exclude`.
  - If you set `test_commands` without a top-level `test_command`, add a rule for templates (e.g. `path: app/**/*.erb`), or exclude them. Otherwise a run with mutations in a template stops with exit code `2`.
- **Breaking (exit code and score):** Mutant `timeout` results are now counted as detected while remaining distinct from `killed` in per-mutation results, counts, `text` diffs, and `json` output:
  - Normal runs now exit `0` when `survived == 0` (even if one or more mutations timed out) and exit `1` only when `survived >= 1`. Baseline timeouts continue to exit `2`.
  - Mutation score in `text` and `json` reports is now `(killed + timeout) / total * 100` instead of `killed / total * 100` (`ignored` remains excluded and 0 active mutations remains `100.00%`).
  - When one or more mutations time out, a warning is written to `stderr` reporting the timeout count and advising re-running with a higher `--timeout` if timeouts are unexpected (never written to `json` `stdout`).
- `argument_swap` no longer swaps two literal names in receiverless declarations that only list names, such as `attr_reader :a, :b`, `private :a, :b`, and `delegate :a, :b, to: :x`, because either order declares the same things. Other arguments of these calls are still swapped.
