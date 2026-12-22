# rbymtnts

Runner-agnostic, [Prism](https://ruby.github.io/prism/)-based mutation testing for Ruby (`>= 3.3.0`).

`rbymtnts` mutates Ruby source files in isolated temporary copies of your project and runs your existing test command (Minitest, RSpec, or any shell command) against each mutant—leaving your working tree untouched. It supports full and Git-diff runs, parallel workers, YAML and inline comment ignores, and `text` / `json` output, with only `prism (>= 1.5.2, < 3)` and the Ruby standard library as runtime dependencies.

## Installation

Requires Ruby `>= 3.3.0`.

`rbymtnts` is not published on RubyGems.org. Install it directly from GitHub by pinning a commit SHA in your `Gemfile`:

```ruby
group :development, :test do
  gem "rbymtnts", github: "gin0606/rbymtnts", ref: "<commit-sha>", require: false
end
```

Omit `ref:` to track the `main` branch instead.

Then run:

```bash
bundle install
```

## Quick Start

Create a `.rbymtnts.yml` at the root of your project:

```yaml
test_command: bundle exec rake test
```

Run mutation testing via Bundler:

```bash
bundle exec rbymtnts
```

Or pass `--test-command` directly without a configuration file:

```bash
bundle exec rbymtnts --test-command "bundle exec rspec" app/models/user.rb
```

Each worker executes `test_command` inside an isolated temporary copy of your project using a clean Bundler environment (`Bundler.with_unbundled_env`), so include `bundle exec` in `test_command` when your project uses Bundler. If your project installs gems locally into `vendor/bundle` via `.bundle/config`, see [Projects Using Local `vendor/bundle`](#projects-using-local-vendorbundle-bundleconfig). If your tests read frontend assets from `node_modules`, see [Tests Depending on `node_modules`](#tests-depending-on-node_modules). Before testing mutations, `rbymtnts` runs a baseline test pass on every worker workspace; if the baseline fails or times out, execution stops immediately with exit code `2`.

## Usage

```bash
# Run all mutations configured in .rbymtnts.yml
bundle exec rbymtnts

# Target specific files, line ranges, directories (recursively **/*.rb), or glob patterns
bundle exec rbymtnts lib/my_gem/parser.rb lib/my_gem/models
bundle exec rbymtnts lib/my_gem/parser.rb:10-40 lib/my_gem/parser.rb:85

# Diff mode: mutate only lines changed since merge-base with main (including uncommitted and untracked files)
bundle exec rbymtnts --base main

# Diff mode: mutate only uncommitted changes (staged, unstaged, and untracked files)
bundle exec rbymtnts --uncommitted

# Re-run only specific mutation IDs (from a file or stdin)
bundle exec rbymtnts --only-ids-file survived_ids.txt
jq -r 'select(.type == "mutation" and .status == "survived") | .id' results.jsonl | bundle exec rbymtnts --only-ids-file -

# List generated mutations without running tests (test_command not required)
bundle exec rbymtnts --list

# Output JSON report (also works with --list)
bundle exec rbymtnts --format json
bundle exec rbymtnts --include-output --format json
bundle exec rbymtnts --show-ignored --format json
bundle exec rbymtnts --list --format json --show-ignored

# Stream each completed mutation result to a JSONL file (can be combined with --format text or json)
bundle exec rbymtnts --output-jsonl results.jsonl

# Run with 4 parallel workers and a custom timeout
bundle exec rbymtnts -j 4 --timeout 15
```

- **`stdout`** receives the final mutation report (`text` or `json`) or `--list` output.
- **`stderr`** receives real-time progress logs (baseline timing, per-mutant status), warnings (such as when mutations time out), and error messages. `--list` does not emit progress logs.

## CLI Options

```text
Usage: rbymtnts [options] [PATH ...]
```

Positional `[PATH ...]` arguments accept files (optionally with `:LINE` or `:START-END` line ranges), directories (searched recursively for `**/*.rb`), or glob patterns within the project root, overriding `paths` from `.rbymtnts.yml`.

| Option | Default | Description |
| --- | --- | --- |
| `-c, --config PATH` | `.rbymtnts.yml` | Path to configuration file. If omitted and `.rbymtnts.yml` does not exist, defaults are used; if explicitly specified and missing, fails with exit code `2`. |
| `--test-command COMMAND` | — | Command to run tests. Overrides `test_command` in config. Required unless `test_command` is set in config or `--list` is set. |
| `-j, --jobs N` | `1` | Number of parallel workers (integer `>= 1`). Overrides `jobs` in config. |
| `--timeout SECONDS` | auto | Timeout in seconds per test command invocation (positive number; also applied to baseline runs when explicitly set). Overrides `timeout` in config. Defaults to `max(baseline_duration * 5.0, 30.0)`. |
| `--format FORMAT` | `text` | Output format: `text` or `json`. |
| `--include-output` | `false` | Include truncated `stdout_excerpt` and `stderr_excerpt` (up to 4,096 bytes each) per mutation in `--format json` and `--output-jsonl` output. |
| `--show-ignored` | `false` | Include `"ignored_mutations"` details (source, reason, and rule index or directive line) in `--format json` and `--list --format json` output. Rejected with exit code `2` when `--format` is `text`. |
| `--output-jsonl PATH` | — | Stream per-mutation results as JSON Lines (`.jsonl`) to `PATH`, overwriting any existing file. Independent of `--format text\|json`; cannot be combined with `--list`. |
| `--only-ids-file PATH` | — | Filter active mutations (after ignore rules) to the 64-character lowercase hex IDs listed in `PATH` (one per line; blank and `#` comment lines ignored; `-` reads `stdin`). Works with both `--list` and normal execution. |
| `--base REF` | — | Mutate only lines changed since `merge-base` with `REF` (including staged, unstaged, and untracked files). Cannot be combined with `--uncommitted`. |
| `--uncommitted` | `false` | Mutate only uncommitted changes (staged, unstaged, and untracked files). Cannot be combined with `--base`. |
| `--list` | `false` | List generated mutations without running tests. |
| `-v, --version` | — | Show version. |
| `-h, --help` | — | Show help message. |

### Targeting Line Ranges & Mutation IDs

- **Line ranges (`PATH:LINE` / `PATH:START-END`)**: Accepted only in CLI positional `[PATH ...]` arguments (rejected with exit code `2` in `.rbymtnts.yml` `paths`).
  - Multiple ranges for the same file are unioned; mixing a full-file path (or directory/glob covering that file) with a line range targets the entire file.
  - Combined with `--base` or `--uncommitted`, the effective range is the intersection with changed lines (untracked files match all lines, so `untracked.rb:10-20` targets lines `10-20`; disjoint ranges yield `0` mutations).
  - Attaching `:LINE` to a directory or glob, reversed ranges (`20-10`), line numbers `<= 0`, or malformed syntax fails with exit code `2`.
- **Mutation ID filtering (`--only-ids-file PATH`)**: Applies to active mutations after ignore rules (`disabled_mutators`, `ignore`, and inline `# rbymtnts:` directives), in both `--list` and normal runs.
  - Leading and trailing spaces, tabs, and carriage returns are stripped from each line. Blank lines and lines starting with `#` are then ignored. Each remaining line must match `/^[0-9a-f]{64}$/` (duplicate IDs are deduplicated; an empty or comment-only file selects `0` mutations).
  - Missing files, directories, unreadable inputs, or invalid IDs fail with exit code `2`.
  - If any requested IDs do not match active mutations, `rbymtnts` warns once on `stderr` with the unmatched count as soon as discovery finishes, before writing results or running the baseline. You still get the warning if the baseline or output fails or the run is interrupted later.

## Exit Codes

| Code | Meaning |
| --- | --- |
| `0` | All active mutations were detected (`0` survived; both `killed` and `timeout` count as detected), no active mutations were generated, or `--list` / `--version` / `--help` succeeded. |
| `1` | One or more mutations survived. |
| `2` | Execution error (invalid CLI arguments or configuration, missing `test_command`, invalid comment directive, baseline test failure or timeout, or Git error). |
| `141` | Standard output pipe closed early by a downstream consumer (`128 + SIGPIPE`); exits without printing an `Error:` message to `stderr`. |

On `SIGINT` or `SIGTERM` during a run, `rbymtnts` terminates active worker process groups, cleans up temporary workspaces, and exits with `128 + signal_number` (e.g. `130` for `SIGINT`, `143` for `SIGTERM`). With `--output-jsonl`, cancellation ends when the summary write begins (see [Streaming JSONL Output](#streaming-jsonl-output)).

If the filesystem prevents a workspace from being removed, cleanup continues for the other workers and the affected directory may require manual removal. Outside signal interruption, the run reports an error (exit code `2`); on `SIGINT` or `SIGTERM`, the signal exit status takes precedence.

### Score & Timeouts

Mutation score (in both `text` and `json` output) is `(killed + timeout) / total * 100`, rounded to 2 decimal places (`100.00%` when `total == 0`). `ignored` mutations are excluded from `total` and the score. Individual `timeout` results and counts remain separate from `killed` in `text` diffs, summaries, and `json` entries.

Mutant timeouts count as detected because mutations such as infinite loops prevent the test suite from completing normally. Because exceeding the time limit cannot distinguish an infinite loop from a slow test run, a slow mutation that would otherwise survive can be miscounted as detected. Whenever one or more mutations time out, `rbymtnts` prints a warning to `stderr` so you can re-run with a higher `--timeout` (or `timeout` in `.rbymtnts.yml`) to verify whether those mutations survive. Baseline timeouts still fail with exit code `2`.

Counting timeouts as detected does not shorten wait time when a mutation loops until the timeout. If a known infinite-loop mutation slows down runs, you can optionally exclude it with a [comment directive](#ignoring-mutations-with-comments) (e.g. `# rbymtnts:disable numeric_literal, numeric_boundary -- infinite loop on 0 step`); note that excluded mutations are counted under `ignored` and removed from mutation testing altogether.

### JSON Output

`--format json` writes a JSON object to `stdout` with:

- `rbymtnts_version`: `rbymtnts` version (`String`)
- `summary`: `{ "total", "killed", "survived", "timeout", "ignored", "score" }`
- `baseline_duration`: baseline duration in seconds (`Float` or `null` when `total == 0`)
- `timeout_seconds`: effective timeout per mutant in seconds (`Float` or `null` when `total == 0` and no timeout is configured)
- `file_digests`: object mapping each discovered target file path (UTF-8 scrubbed relative path) to the lowercase SHA-256 hex digest of its raw source bytes. If distinct paths have the same UTF-8 display name, both JSON and JSONL reporting fail with exit code `2` rather than dropping a digest.
- `mutations`: array of mutation result objects, each containing:
  - Definition fields: `id`, `file_path`, `start_line`, `end_line`, `mutator`, `method_scope`, `original`, `replacement`, `before_lines`, `after_lines`
    - `id`: deterministic 64-character lowercase SHA-256 hex identifier derived from the ASCII-8BIT concatenation `"v1\0" + file_path + "\0" + mutator + "\0" + start_offset + "\0" + end_offset + "\0" + replacement_bytes` (raw relative path bytes before UTF-8 scrubbing, 0-based byte offsets as decimal ASCII strings, and raw replacement bytes), stable across `-j` parallelism and unrelated target files
  - Execution fields:
    - `status`: `"killed"`, `"survived"`, or `"timeout"`
    - `duration`: execution time in seconds (`Float`)
    - `exit_status`: observed process exit code (`Integer` or `null`, e.g. `null` when terminated by a signal)
    - `termsig`: observed terminating signal number (`Integer` or `null`, e.g. `9` for `SIGKILL` or `15` for `SIGTERM` when directly terminated by signal; `null` on normal exit or when a shell wrapper translates a signal into an exit code)
  - Optional output fields (included **only** when `--include-output` is specified):
    - `stdout_excerpt`: UTF-8 scrubbed `stdout` from the test command (`String`)
    - `stderr_excerpt`: UTF-8 scrubbed `stderr` from the test command (`String`)
    - Each excerpt is capped at **4,096 bytes**. Output exceeding 4,096 bytes is truncated using head+tail (up to 1,024 leading bytes + `\n... [truncated] ...\n` + trailing bytes within the 4,096-byte budget) on UTF-8 character boundaries so both early load errors and trailing test failure details are preserved as valid UTF-8.
- `ignored_mutations` (included **only** when `--show-ignored` is specified; rejected with exit code `2` under `--format text`): array of ignored mutation objects whose length always equals `summary.ignored` (or `ignored` under `--list`), deduplicated per file by `mutated_bytes` SHA-256 (excluding any mutation that also exists as an active mutation, and keeping the first reached ignored mutation per duplicate key). Each object contains the mutation definition fields (`id`, `file_path`, `start_line`, `end_line`, `mutator`, `method_scope`, `original`, `replacement`, `before_lines`, `after_lines`) plus:
  - `ignore_source`: `"disabled_mutator"`, `"config_ignore"`, or `"inline_directive"` (when multiple conditions match, precedence is `disabled_mutator` > `config_ignore` first matching rule > `inline_directive`)
  - `ignore_reason`: trimmed `-- <reason>` text for `inline_directive`, or `null` when absent or for `disabled_mutator` / `config_ignore`
  - `ignore_rule_index`: 0-based index into `.rbymtnts.yml` `ignore` (present only when `ignore_source` is `"config_ignore"`)
  - `directive_line`: 1-based source line of the matching `# rbymtnts:` directive comment (present only when `ignore_source` is `"inline_directive"`)

Recording `exit_status`, `termsig`, and `--include-output` excerpts does not change `killed` / `survived` / `timeout` classification, mutation score, or CLI exit codes.

`--list --format json` writes `{ "total", "ignored", "mutations" }` (plus `"ignored_mutations"` when `--show-ignored` is specified) where each entry in `"mutations"` contains only the definition fields (no execution or output fields).

### Streaming JSONL Output

`--output-jsonl PATH` streams mutation results to `PATH` as newline-delimited JSON (one compact JSON object per line), independently of `--format text` or `--format json` on `stdout`.

- `PATH` is opened in binary overwrite mode (`"wb"`) at execution start; if `PATH` cannot be opened for writing, `rbymtnts` fails with exit code `2` before running tests.
- Combining `--output-jsonl` with `--list` is rejected with exit code `2`.
- Record types written to `PATH` (each written under a mutex and flushed immediately):
  - `header` (written once after target discovery): `{ "type": "header", "schema_version": 1, "rbymtnts_version": "...", "file_digests": { ... } }`
  - `mutation` (written once per completed mutation, in completion order under `-j 2+`): `{ "type": "mutation", ... }` containing the same definition fields (`id`, `file_path`, `start_line`, `end_line`, `mutator`, `method_scope`, `original`, `replacement`, `before_lines`, `after_lines`), execution fields (`status`, `duration`, `exit_status`, `termsig`), and optional `--include-output` fields (`stdout_excerpt`, `stderr_excerpt`) as `--format json` entries
  - `summary` (written once on normal completion, including when 0 active mutations are generated): `{ "type": "summary", "total": ..., "killed": ..., "survived": ..., "timeout": ..., "ignored": ..., "score": ..., "baseline_duration": ..., "timeout_seconds": ... }`
- On baseline failure (`BaselineError`), `PATH` contains only the `header` line (no `summary`).
- Before the summary write begins, `SIGINT` or `SIGTERM` leaves only the `header` and completed `mutation` lines in `PATH` (0 bytes if interrupted during discovery). Once the summary write begins, the runner ignores these signals through file close and keeps the normal result and exit status.
- `IOError` or `SystemCallError` while writing to `PATH` fails the run with exit code `2` instead of being silently ignored.

## Configuration (`.rbymtnts.yml`)

Unknown configuration keys are rejected with exit code `2`.

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `test_command` | String | — | Shell command run in each worker workspace to execute tests. Required unless `--test-command` or `--list` is given. |
| `paths` | Array of Strings | `lib/**/*.rb`, `app/**/*.rb` (whichever of `lib/` and `app/` exist) | Target files, directories, or glob patterns to mutate. Overridden by positional `[PATH ...]` arguments. `:LINE` / `:START-END` line-range syntax is not supported in `.rbymtnts.yml`. |
| `exclude` | Array of Strings | `[]` | Path or glob patterns excluded from mutation generation. Excluded files are still copied into worker workspaces. |
| `jobs` | Integer (`>= 1`) | `1` | Number of parallel worker workspaces/threads (capped at the number of active mutations). Overridden by `-j` / `--jobs`. |
| `timeout` | Positive Number | auto (`max(baseline * 5.0, 30.0)`) | Timeout in seconds per test command invocation (also applied to baseline runs when explicitly set). Overridden by `--timeout`. |
| `copy_exclude` | Array of Strings | `[.git, tmp, log, node_modules, .bundle, vendor/bundle, .axon]` | Additional path/glob patterns (matching dotfiles) skipped when copying the project into temporary workspaces. Merged with defaults (even `copy_exclude: []` keeps the default exclusions); matched paths are also excluded from mutation discovery. |
| `enabled_mutators` | Array of Strings | `[]` | Opt-in mutator identifiers added to the default mutator set. Enabling an already-default mutator is allowed; listing the same identifier in both `enabled_mutators` and `disabled_mutators`, or using an unknown identifier, fails with exit code `2`. |
| `disabled_mutators` | Array of Strings | `[]` | Mutator identifiers disabled globally across all files. Disabling an unselected opt-in mutator is allowed (unselected opt-in mutators are not generated or counted in `ignored`). |
| `rails_controller_superclasses` | Array of Strings | `[]` | Additional Ruby constant paths (e.g. `Api::Base`, `ActionController::Metal`; optional leading `::` is normalized) matched against the superclass written in `class ... < ...` as [Rails controller](#rails-models-controllers-and-concerns) base classes in any file path. Invalid constant paths fail with exit code `2`. |
| `ignore` | Array of Mappings | `[]` | Fine-grained ignore rules (see below). |

### Ignore Rules (`ignore`)

Each entry in `ignore` is a mapping specifying at least one of the following keys. Keys within a single rule are combined with **AND**; multiple rules are combined with **OR**.

- `path`: Relative file path, directory prefix, or glob pattern within the project root.
- `method`: Statically resolved method scope—instance method (`Foo::Bar#baz`), singleton/class method (`Foo::Bar.baz`), top-level method (`#helper`), or methods defined directly inside an [`ActiveSupport::Concern`](#activesupportconcern-blocks) `included` (`Mod#foo`) or `class_methods` (`Mod.bar`) block.
- `mutators`: Non-empty array of valid mutator identifiers.

### Full Example

```yaml
test_command: bundle exec rspec
paths:
  - app/models/**/*.rb
  - app/services/**/*.rb
exclude:
  - app/models/concerns/legacy_*.rb
jobs: 4
timeout: 30
copy_exclude:
  - storage
  - public/assets
enabled_mutators:
  - alias_swap
disabled_mutators:
  - safe_navigation
rails_controller_superclasses:
  - CustomWeb::Base
ignore:
  - path: app/services/audit_logger.rb
    mutators:
      - method_body
  - path: app/models/user.rb
    method: User#cache_key
    mutators:
      - arithmetic
      - conditional
  - method: User.system_account
```

### Parallel Execution & Rails Databases (`TEST_ENV_NUMBER`)

`rbymtnts` sets the following environment variables for each worker's baseline and mutant runs:

- `RBYMTNTS_WORKER`: 1-based worker number (`"1"`, `"2"`, `"3"`, ...). Always set.
- `TEST_ENV_NUMBER`: Set **only when `jobs > 1`**, following the `parallel_tests` convention—`""` (empty string) for worker `1`, `"2"` for worker `2`, `"3"` for worker `3`, and so on. Not set when `jobs == 1`.

For a Rails application running parallel workers against separate test databases:

1. Parameterize the test database name in `config/database.yml`:

   ```yaml
   test:
     <<: *default
     database: myapp_test<%= ENV["TEST_ENV_NUMBER"] %>
   ```

2. Prepare a test database for each worker (example for `jobs: 2`):

   ```bash
   RAILS_ENV=test bundle exec rails db:prepare
   TEST_ENV_NUMBER=2 RAILS_ENV=test bundle exec rails db:prepare
   ```

3. Configure `.rbymtnts.yml`:

   ```yaml
   test_command: bundle exec rspec
   paths:
     - app/models/**/*.rb
     - app/services/**/*.rb
   jobs: 2
   copy_exclude:
     - storage
     - public/assets
   ```

### Projects Using Local `vendor/bundle` (`.bundle/config`)

`rbymtnts` excludes `.bundle` and `vendor/bundle` from temporary worker workspaces by default (`copy_exclude` is always merged with defaults, so even `copy_exclude: []` does not copy them) and runs `test_command` under `Bundler.with_unbundled_env`, which strips `BUNDLE_*` environment variables inherited from the outer shell.

In projects configured with `bundle config set --local path vendor/bundle` (including CI setups such as `ruby/setup-ruby` with `bundler-cache: true`), running `test_command: bundle exec ...` fails on the baseline pass with `Bundler::GemNotFound` (exit code `2`)—even if `BUNDLE_PATH` is exported in the parent shell or `vendor/bundle` alone is symlinked into the workspace.

To resolve gems from the original tree's `vendor/bundle` without changing workspace exclusions, set an **absolute** `BUNDLE_PATH` inside `test_command` (where it is evaluated after `Bundler.with_unbundled_env`):

- **CLI override (convenient for CI or one-off runs):**

  ```bash
  bundle exec rbymtnts --test-command "BUNDLE_PATH=\"$PWD/vendor/bundle\" bundle exec rspec"
  ```

- **`.rbymtnts.yml` with a non-`BUNDLE_*` environment variable** (preserved across `Bundler.with_unbundled_env`):

  ```yaml
  test_command: BUNDLE_PATH="${APP_ROOT:?Set APP_ROOT to the project root}/vendor/bundle" bundle exec rspec
  ```

  ```bash
  APP_ROOT="$PWD" bundle exec rbymtnts
  ```

Additional notes:

- **Other `.bundle/config` settings**: Because `.bundle/config` is not copied, pass any other local Bundler settings required to materialize the bundle alongside `BUNDLE_PATH` inside `test_command`—most commonly `BUNDLE_WITHOUT` when excluded groups are not installed in `vendor/bundle` (for example, `BUNDLE_PATH="..." BUNDLE_WITHOUT=production bundle exec rspec`), or `BUNDLE_DEPLOYMENT=true` / `BUNDLE_FROZEN=true`.
- **Do not point `BUNDLE_APP_CONFIG` at the original `.bundle` directory**: In Bundler's configuration precedence, local `.bundle/config` overrides environment variables, so a relative `BUNDLE_PATH: "vendor/bundle"` in `.bundle/config` overrides `ENV["BUNDLE_PATH"]` and fails inside the temporary workspace. It also exposes the original `.bundle/config` to modification if a test runs `bundle config --local`.
- **Compatibility**: Passing `BUNDLE_PATH` inside `test_command` works with `bundle exec`, binstubs using `bundler/setup`, parallel workers (`-j`), and relative `path:` gems inside the project (which continue to load from each worker's mutated workspace copy).
- **Side effects and write impact**:
  - **`.bundle/config`**: Remains isolated and untouched when passing `BUNDLE_PATH` / `BUNDLE_WITHOUT` in `test_command` (without `BUNDLE_APP_CONFIG`); any `bundle config set --local` during tests writes only inside the temporary workspace.
  - **`vendor/bundle`**: Normal `bundle exec` / `bundler/setup` test runs do not write to `vendor/bundle` (even when `vendor/bundle` is read-only). However, `BUNDLE_PATH` points directly to the original tree's `vendor/bundle` rather than a read-only mount or per-worker copy, so any test or subprocess that explicitly writes into `BUNDLE_PATH` or a gem directory (such as running `bundle install` or writing gem-internal caches) modifies the original `vendor/bundle` and can affect other parallel workers.

### Tests Depending on `node_modules`

`rbymtnts` excludes the root-level `node_modules` directory from temporary worker workspaces by default. Because `copy_exclude` is always merged with the defaults, setting `copy_exclude: []` does **not** remove `node_modules` from the exclusion list.

When tests read frontend assets during execution—for example, Rails request or system specs that render views or compile stylesheets importing files from `node_modules` (such as `node_modules/pkg/styles.scss`)—the same tests can pass in the original working tree but fail on the baseline pass in `rbymtnts` with missing-file or asset-load errors (such as `ENOENT`) and exit code `2`.

To share the original tree's `node_modules` without copying it into each worker workspace, create a symlink to it inside `test_command` only when it does not already exist. Each worker reuses its temporary workspace across the baseline pass and every subsequent mutant run, so checking `[ ! -L node_modules ]` keeps the command idempotent on repeated invocations. Pass the original project root as an **absolute** path (relative paths will not resolve inside the temporary workspace):

- **CLI override (convenient for CI or one-off runs):**

  ```bash
  bundle exec rbymtnts --test-command "if [ ! -L node_modules ]; then ln -s \"$PWD/node_modules\" node_modules; fi && bundle exec rspec"
  ```

- **`.rbymtnts.yml` with a non-`BUNDLE_*` environment variable** (preserved across `Bundler.with_unbundled_env`):

  ```yaml
  test_command: 'if [ ! -L node_modules ]; then ln -s "${APP_ROOT:?Set APP_ROOT to the project root}/node_modules" node_modules; fi && bundle exec rspec'
  ```

  ```bash
  APP_ROOT="$PWD" bundle exec rbymtnts
  ```

Additional notes:

- **Not read-only (write impact on the original tree and other workers)**: The symlink points directly to the original working tree's `node_modules` directory rather than a read-only mount or per-worker copy. Any test, asset compiler, or subprocess that writes under `node_modules` (such as tool caches in `node_modules/.cache` or generated files) modifies the original tree's `node_modules`, leaves those files behind after the run, and can affect other parallel workers (`-j`). When cleaning up temporary workspaces, `rbymtnts` removes only the symlink itself and does not delete the original `node_modules`.
- **Monorepos and local dependencies**: In monorepos (such as Yarn or pnpm workspaces) or projects with locally linked dependencies, symlinks inside the original `node_modules` resolve relative to the original working tree rather than the worker's temporary copy. Requiring or importing a local workspace package through the symlinked `node_modules` can therefore read files from the original tree instead of the worker's isolated copy.
- **Opt-in via `test_command`**: Because whether sharing `node_modules` is safe depends on how your project and tests use it (not solely on the package manager), `rbymtnts` keeps `node_modules` excluded by default and does not provide a built-in sharing setting.

## Ignoring Mutations with Comments

Use `# rbymtnts:` comments to ignore equivalent or intentionally untested mutations directly in source code. Three forms are supported, each accepting optional mutator identifiers and an optional `-- <reason>` suffix:

1. **End-of-line** (applies to that line only):

   ```ruby
   value = flag ? a : b # rbymtnts:disable conditional -- equivalent fallback
   ```

2. **Next line** (standalone comment; applies to the immediately following line):

   ```ruby
   # rbymtnts:disable-next-line method_body -- logging side effect only
   def log_event(message)
     logger.info(message)
   end
   ```

3. **Block** (standalone comments; disables until re-enabled):

   ```ruby
   # rbymtnts:disable conditional, logical -- defensive guard
   if ready? && initialized?
     start!
   end
   # rbymtnts:enable conditional, logical
   ```

Rules:

- Omit mutator names to apply to **all** mutators (e.g. `# rbymtnts:disable -- equivalent`).
- Separate multiple mutator names with commas and/or spaces (e.g. `conditional, logical` or `conditional logical`).
- Reasons start with `--` surrounded by whitespace (or at end of line), e.g. `# rbymtnts:disable boolean -- reason` (`--reason` without a space is rejected as an unknown mutator).
- `disable-next-line` and `enable` must be on their own comment lines; placing them at the end of a code line raises an error (exit code `2`). Unknown mutator names or malformed directives also fail with exit code `2`.
- An end-of-line `# rbymtnts:disable` on a heredoc's opening line, or `# rbymtnts:disable-next-line` directly above it, covers mutations inside that heredoc's body (`heredoc`, `string_interpolation`, `rails_ar_order`, and expressions inside `#{...}`, including backtick heredocs and multiple heredocs opened on the same line). When an opening-line directive matches, inline/next-line directives on the mutation's own lines take precedence over it, and it takes precedence over an enclosing block directive (except `method_body`, which checks `def`-line and whole-body rules first); for nested heredocs, the innermost matching opening line wins.
- `regexp` mutations inside a regular expression that spans several lines are on lines whose `#` starts a comment of the pattern (in extended mode) or is part of it, not a Ruby comment, so they can only be ignored with a block (`disable` before the literal, `enable` after it) or an [`ignore`](#ignore-rules-ignore) rule. The flag mutation is on the closing line, where a directive at the end of the line covers it.
- For `method_body`, placing a directive on or directly above the `def` line (or disabling all non-blank, non-comment lines of the body with a block) ignores the mutation.

## Mutators

40 default mutators are enabled out of the box, and opt-in mutators can be added via `enabled_mutators`. Generated mutations that produce invalid Ruby syntax (as parsed by Prism) or duplicate another mutation on the same file are automatically skipped. Unselected opt-in mutators are skipped before generation and are not counted in `ignored`.

### Default Mutators

| Identifier | Transformations | Notes |
| --- | --- | --- |
| `boolean` | `true` → `false`, `false` → `true` | |
| `conditional` | `if` / `elsif` / `unless` / `? :` condition → `true`, `false` | Skips redundant replacement when condition is already `true` or `false`, and skips conditions containing heredocs. |
| `case_branch` | Each `when` clause of a `case` with two or more clauses → removed, one at a time; each condition of a `when` with two or more conditions → removed, one at a time; the body of the only `when` clause → `nil` (e.g., `case x when 1 then a when 2, 3 then b end` → without `when 1 then a` / without `when 2, 3 then b` / `when 3 then b` / `when 2 then b`) | Covers `case` with and without a subject (`case x` / `case`), clauses with `then`, `;`, or a line break, splat conditions (`when *LIST`), and nested `case` (each mutated on its own). A `case` needs at least one `when`, so the only clause is not removed; its body becomes `nil`, so a value that matches it gives `nil` instead of reaching `else` (an empty body, already `nil`, is left alone). Removing a clause keeps the line breaks and comments in it, so the lines after it do not move. A condition goes with its separating comma; the last one goes with the comma before it even across a line break, since a comma left at the end of the line would make the body a condition. `else` is never removed. Excludes `case`/`in` pattern matching, the clauses at the end whose bodies give `nil` (empty or `nil`) and whose conditions are all literals (numbers, strings, symbols, `nil`, `true`, `false`, and ranges of them), and their conditions, when `else` gives `nil` too (empty, `nil`, or no `else`), since a value matching them gives `nil` either way and no other condition is skipped or newly reached, clauses, conditions, and bodies that contain a heredoc or span the body of one opened earlier on their line, that first define a local variable of the enclosing scope that is read after them before any later assignment to it (`when 1 then y = 2` followed by `y`), since those reads would become method calls, and that hold the only reads in the enclosing block of one of its implicit parameters (`_1`..`_9`, `it`), since the block's parameters could change. |
| `rescue_body` | Each body of a `rescue` clause → `nil`, one at a time; the expression after a `rescue` modifier → `nil` (e.g., `rescue KeyError => e then log(e); :missing` → `rescue KeyError => e then nil`, `Integer(s) rescue 0` → `Integer(s) rescue nil`) | Covers the `rescue` clauses of `begin`, of method, `do` block, lambda, class, module, and `class << ...` bodies, each of several clauses on its own, nested `begin` (each mutated on its own), and modifiers (including endless `def` and assignments), whether the body gives a value, logs, or ends with `raise`, `retry`, or `return`. The exception is still caught, but it is no longer handled, raised again, or retried: the exception classes, the exception variable, the other clauses, `else`, and `ensure` stay. Line breaks and comments between the statements of a body stay, and the line breaks inside a modifier's expression go before `nil` (where the expression may continue after `rescue`), so the lines after it do not move. Excludes bodies that are empty, bodies and modifier expressions made only of `nil` and empty parentheses `()` (including nested parentheses and compound statements such as `(())` and `(nil; ())`), `rescue` clause bodies on a `begin` directly returning from a `def` or `->` lambda (an implicit `begin`, or an explicit `begin` reached only through trailing statements and parentheses of its body, not in a loop or followed by another statement) made only of optional `nil`/`()` statements ending with `return` with no argument or a single `nil`/`()` argument, `rescue` clause bodies on a `begin` directly returning from a block or `->` lambda made only of optional `nil`/`()` statements ending with `next` with no argument or a single `nil`/`()` argument, bodies and expressions that contain a heredoc or span the body of one opened earlier on their line, bodies with an embedded document (`=begin`) between their statements, bodies that first assign a local variable (one that is not a parameter and not assigned before them in its scope) that is read after them before any other assignment to it (`rescue then message = "failed"` followed by `puts message`), since that read would become a method call, and bodies that hold the only reads in a block of one of its implicit parameters (`_1`..`_9`, `it`), since the block's parameters could change. |
| `rescue_exception_removal` | Each exception expression in a `rescue` clause with two or more exceptions → removed, one at a time (e.g., `rescue KeyError, IndexError => e` → `rescue IndexError => e` / `rescue KeyError => e`, `rescue *ERRORS, TypeError` → `rescue TypeError` / `rescue *ERRORS`) | Covers explicit `begin` and implicit `def` / block / lambda / class / module / `class << ...` `rescue` clauses, including splats (`*ERRORS`), `then`, `=> e`, and multi-line exception lists (joining or using `\` line continuation when needed so removing the first exception never turns the clause into a catch-all `rescue` or changes the AST). Verifies via Prism re-parse that the mutated clause has one fewer exception and preserves its `=>` reference and body. Excludes single-exception or bare `rescue` clauses, `rescue` modifiers, exceptions that contain a heredoc or cross a heredoc body, exceptions that first define a local variable of the enclosing scope read after them before any later assignment to it, and exceptions that hold the only reads in the enclosing block of one of its implicit parameters (`_1`..`_9`, `it`). |
| `rescue_clause_removal` | Each `rescue` clause whose body is skipped by `rescue_body` (empty, `nil` / `()`-only, or directly returning `return [nil]` / `next [nil]`) → removed, one at a time (e.g., `begin; work; rescue KeyError; nil; end` → `begin; work; end`) | Complements `rescue_body` without duplicating it by targeting only `rescue` clauses of explicit `begin` and implicit `def` / block / lambda / class / module / `class << ...` bodies whose bodies are empty, `nil` / `()`-only, or directly returning `return [nil]` (in `def` or `->` lambdas) or `next [nil]` (in blocks or `->` lambdas). Keeps subsequent `rescue`, `else`, and `ensure` clauses as well as line breaks and comments in the removed clause so following lines do not move. Excludes `rescue` modifiers, clauses with substantive bodies (handled by `rescue_body`), empty `begin` bodies, the sole `rescue` clause when an `else` clause is present, clauses with an embedded document (`=begin`), clauses whose exception list or `=>` reference contains a heredoc or whose removal crosses a heredoc body, clauses that first define a local variable of the enclosing scope read after them before any later assignment to it, and clauses that hold the only reads in the enclosing block of one of its implicit parameters (`_1`..`_9`, `it`). |
| `logical` | `&&` ↔ `\|\|`, `and` ↔ `or`, unary `!x` / `not x` → `x` | Preserves `not(x)` parentheses; skips explicit dot-call `x.!`. |
| `logical_side_removal` | `a && b` → `a`, `b`; `a \|\| b` → `a`, `b`; `a and b` → `a`, `b`; `a or b` → `a`, `b` | Covers `&&`, `\|\|`, `and`, and `or` across conditions, expressions, and multi-operand chains (mutating each logical node on its own). Wraps the kept operand in `(...)` when direct substitution would alter surrounding operator binding or AST structure, and skips replacements that do not preserve the surrounding AST spine (such as keeping a void control-flow expression inside a condition). Excludes compound assignments (`&&=`, `\|\|=`), removals whose dropped operand contains a heredoc or crosses a line opening a heredoc, removals whose dropped operand holds the only reads in the enclosing block of one of its implicit parameters (`_1`..`_9`, `it`), and local-variable writes in the dropped operand that are read outside it (when removing the left operand, any write to a variable read before or after it, including parameters forwarded by bare `super`; when removing the right operand, a write that first defines a variable read after it before any later assignment to it). |
| `comparison` | `==` ↔ `!=`, `<` → `<=` / `>`, `<=` → `<`, `>` → `>=` / `<`, `>=` → `>` | Binary single-argument calls only (non-splat). |
| `arithmetic` | `+` ↔ `-`, `*` ↔ `/` | Binary single-argument calls only; excludes unary `+@`/`-@` and compound assignments (`+=`, etc.). |
| `range_boundary` | `a..b` ↔ `a...b`, `..b` ↔ `...b` | Covers bounded (`a..b`, `a...b`) and beginless (`..b`, `...b`) ranges of any operand expressions, including pattern-matching ranges (`in 1..5`), inserting a trailing space when replacing `...` before a beginless range endpoint (`1.....2` → `1.. ..2`). Excludes endless ranges (`a..`, `a...`). |
| `method_body` | Non-empty `def` body → `nil` | Supports normal `def`, endless `def`, and implicit `begin`/`rescue`/`else`/`ensure`. Skips empty and `nil`-only bodies (`nil`, `return`, `return nil`, `()`). |
| `block_body` | Non-empty block or lambda body inside `def` → `nil` (e.g., `items.each { \|x\| log(x) }` → `items.each { \|x\| nil }`, `->(x) { compute(x) }` → `->(x) { nil }`) | Covers `do ... end`, `{ ... }`, `-> { ... }`, and `-> do ... end` inside `def` bodies and parameter defaults (including nested blocks and implicit `begin`/`rescue`/`else`/`ensure`), adding separators when needed (`do nil; end`). Skips blocks and lambdas outside `def` (such as class-body DSLs), empty bodies, `nil`-only bodies (`nil`, `()`, `next`, `next nil`, and `return` / `return nil` in lambdas), blocks with implicit parameters (`_1`..`_9`, `it`), and bodies containing a heredoc closing outside the block or crossing an outer heredoc. |
| `default_argument` | Optional positional or keyword parameter default in `def` → removed, making the parameter required (e.g., `def fetch(limit = 10, force: false)` → `def fetch(limit, force: false)` / `def fetch(limit = 10, force:)`) | Covers optional positional parameters at the first or last optional position (excluding the last optional when `*` or `...` follows so Ruby's parameter-ordering syntax stays valid) and all optional keyword parameters in `def` (including endless `def` and multi-line parameter lists, preserving line breaks). Excludes blocks and lambdas, middle optional positional parameters, default values containing or crossing heredocs, and defaults that first define a local variable read after them before any later assignment to it. |
| `method_call` | `select` / `filter` → `reject`, `reject` → `select`, `map` → `each`, `any?` ↔ `all?`, `first` ↔ `last`, `blank?` ↔ `present?` | Replaces only the method name on call expressions (preserving arguments, blocks, safe navigation `&.`, receiverless calls, and hash/keyword shorthand keys such as `{ map: }` → `{ map: each }`). Receiverless calls without parentheses (except argument-less `{ ... }` / `do ... end` blocks) get `self.` when a local variable or parameter with the replacement name is already defined in the enclosing lexical scope. Skips non-call syntax such as local variables, setters (`select=`, `map=`), and symbols. |
| `time_direction` | `.ago` ↔ `.from_now`, `.beginning_of_day` ↔ `.end_of_day`, `.beginning_of_week` ↔ `.end_of_week`, `.beginning_of_month` ↔ `.end_of_month`, `.beginning_of_year` ↔ `.end_of_year` | Replaces only the method name on calls with an explicit receiver (including `self.` and safe navigation `&.`, with or without empty `()`) and no arguments or block. Excludes receiverless calls (including `{ ago: }` shorthand), calls with arguments or blocks (such as `beginning_of_week(:sunday)`), setters, and duration unit methods (`.days`, `.hours`, etc.). |
| `safe_navigation` | `&.` → `.` | Covers safe-navigation method calls (`a&.b`) and compound writes (`a&.b \|\|= c`, `a&.b &&= c`, `a&.b += c`). |
| `numeric_literal` | Non-zero integer / float literal → `0` | Covers positive and signed (`+`/`-`) integer and float literals across constants, declaration arguments, default parameters, and method bodies (inserting a leading space when replacing a keyword-adjacent signed literal such as `return-1` → `return 0`). Excludes zero literals (`0`, `0.0`, `0x0`, `0e0`, `-0`, `-0.0`, etc.), rationals (`1r`), imaginaries (`1i`), `__LINE__`, and boundary increments/decrements. |
| `numeric_boundary` | Integer literal `n` → `n - 1`, `n + 1` (e.g., `0` → `-1` / `1`, `10` → `9` / `11`, `-1` → `-2` / `0`) | Covers all integer literals—including zero, negative, signed (`+`/`-`), underscore-separated, and binary/octal/decimal/hexadecimal radices—across constants, call/declaration arguments, default parameters, range endpoints, subscripts, comparisons, and method bodies. Preserves operator binding (parenthesizing negative bases before `**` such as `0**2` → `(-1)**2` and non-negative replacements in adjacent unary-sign postfix expressions such as `-+1.abs` → `-(2).abs`, and inserting a leading space after keyword-adjacent signed literals such as `return-1` → `return -2` / `return 0`). Excludes floats (`0.0`, `1.5`, `1e2`), rationals (`1r`), imaginaries (`1i`), and `__LINE__`. Outputs identical to `numeric_literal` (`1` → `0`, `-1` → `0`) are deduplicated per file when both are active (disabling only one leaves the shared `0` replacement active via the other), and no equivalence with `comparison` is speculated. |
| `string_literal` | Non-empty plain string literal → `""` | Covers quoted (`"..."`, `'...'`) and percent (`%q(...)`, `%Q(...)`, `%(...)`) non-empty string literals across constants, declaration arguments, default parameters, hash rocket keys (`{ "k" => v }`), implicit concatenation parts, and method bodies (including plain string literals inside `#{...}` expressions). Excludes empty strings (`""`, `''`, `%q()`), interpolated strings and heredocs themselves (and their literal fragments; see `string_interpolation` and `heredoc`), word arrays (`%w`/`%W`), character literals (`?a`), symbols and symbol hash keys (`:a`, `:"a"`, `{ "a": 1 }`), regular expressions, backtick/`%x` strings, and `__FILE__`. |
| `string_interpolation` | Each interpolation in an interpolated string → `#{}`, one at a time; the whole string → `"#{}"` (e.g., `"Hi #{name}!"` → `"Hi #{}!"` / `"#{}"`) | Covers `#{...}`, `#@ivar`, `#@@cvar`, and `#$gvar` in double-quoted and percent (`%Q(...)`, `%(...)`) strings, including multi-line strings, implicit concatenation parts, hash rocket keys, and strings nested inside interpolations. A string whose only content is one interpolation (`"#{name}"`) gets a single mutation. In heredocs, interpolations are only emptied one at a time; emptying the body is left to `heredoc`. Interpolations are emptied rather than deleted so that only the interpolated value disappears: deleting could join the neighbouring text into a new interpolation (`"##{a}{b}"`), a longer escape (`"\1#{a}2"`), or a heredoc terminator, or change the indentation `<<~` removes, and the result stays an unfrozen interpolated string under `# frozen_string_literal: true`. Excludes strings without interpolation (left to `string_literal`), empty interpolations (`#{}`), interpolations that contain a heredoc (a string containing one is not emptied either), word arrays (`%W`), dynamic symbols and symbol keys (`:"a#{b}"`, `%I[...]`, `{"a#{b}": 1}`), regular expressions, and backtick/`%x` commands (including backtick heredocs). |
| `heredoc` | Non-empty heredoc body → empty, keeping the opening token and terminator (e.g., `<<~SQL` / `SELECT 1` / `SQL` → `<<~SQL` / `SQL`) | Covers `<<ID`, `<<-ID`, `<<~ID`, and quoted identifiers (`<<~'ID'`, `<<-"ID"`), with or without interpolation, including several heredocs opened on one line (`[<<~A, <<~B]`), calls on the opening token (`<<~EOS.strip`), and heredocs nested in interpolations. Removes exactly the body's bytes—the lines after the opening line, or after the bodies of heredocs opened earlier on that line—so the rest of the opening line and every other heredoc body stay unchanged. An emptied heredoc no longer interpolates, so under `# frozen_string_literal: true` it is frozen even if the original was not. Excludes empty bodies, backtick heredocs (`` <<~`CMD` ``), and other strings. |
| `regexp` | Each anchor (`\A`, `\z`, `\Z`, `^`, `$`) → removed, one at a time; each quantifier `+` ↔ `*`; each optional `?` → removed; the `i` flag → added or removed, keeping the other flags (e.g., `/\A\d+-v?\z/i` → `/\d+-v?\z/i` / `/\A\d*-v?\z/i` / `/\A\d+-v\z/i` / `/\A\d+-v?/i` / `/\A\d+-v?\z/`) | Covers static `/.../` and `%r` literals with any delimiter and flags (including bare `if /re/` conditions, `=~` with named captures, and `when` clauses), multibyte text, and extended mode (`x` flag or inline `(?x)`), skipping whitespace and `#` comments inside the pattern. Lazy/possessive markers stay with `+`/`*` (`a+?` → `a*?`) and are removed with `?` (`a??` → `a`). Leaves alone escapes (`\^`, `\+`, `\\A`), character classes (`[^$+*?]`), group syntax (`(?:`, `(?=`, `(?<name>`, `(?#...)`), character types (`\d`, `\w`), intervals (`{2,3}`), quantifiers after intervals or other quantifiers (`a{2}?`, `a+ ?` in `x` mode), quantified anchors (`^*`), tokens split by line continuations, removals that would merge neighbours into another escape (`\x4^1` → `\x41`) or break the static literal (`#^{a}` → `#{a}`, `%r*a+*`, `puts /^ a/`), and results that the running Ruby rejects or warns about when the original does not (including unfixed ASCII-only patterns recompiled for UTF-8). Flips `i` only when the pattern contains a backreference, subexpression call, or numbered escape (`\1`, `\101`—a backreference or octal byte by group count) outside inline `i` options, or an element matching ASCII or explicitly written non-ASCII cased letters differently under `i`, skipping patterns without such letters (`/\d+/i`, `/[xX]/`, `/\p{L}/`, `/[a-zA-Z]/u`) and literals entirely under inline `(?i)`/`(?-i)`. Excludes interpolated literals (`/#{x}/`), `Regexp.new`, literals rejected by Ruby or whose structure cannot be determined reliably (classes starting with `]`, unknown `(?` groups, bare `(?x)`/`(?-x)` inside a group), inverting classes/character types, and replacing the whole pattern. |
| `array_element_removal` | Each element of an array literal with two or more elements → removed, one at a time (e.g., `[a, b, c]` → `[b, c]` / `[a, c]` / `[a, b]`, `%w[x y]` → `%w[y]` / `%w[x]`) | Covers bracketed arrays (`[...]`) and word and symbol arrays (`%w`, `%W`, `%i`, `%I`) wherever they appear—constants, arguments, hash values, default parameters, method bodies, and pinned values in patterns (`in ^([a, b])`)—including nested arrays (each mutated on its own), splats (`*a`), and an implicit hash written as the last element (`[a, k: 1]` → `[a]`). Removes the element together with its separating comma (in word arrays, the whitespace next to it on its line), keeping line breaks and comments. An element on a line of its own is removed with only its trailing comma, leaving the previous comma as a trailing comma, so that only that line changes and end-of-line directives and diff filtering select that element alone. Single-element arrays are not mutated, even when `collection_empty` is disabled. Excludes empty arrays, arrays without brackets (`a = 1, 2`, `x = *y`), array and find patterns (`in [a, b]`, `in [*, a, *]`) and word arrays written as value patterns (`in %w[a b]`, `v => %i[a b]`; code that a pattern evaluates as a value—pinned expressions, guard conditions, lambda bodies, and interpolations—is mutated), elements that contain a heredoc or span the body of a heredoc opened earlier on their line, the last element when `<<` followed by a word character or quote earlier on its line may open a heredoc (even in a string) and no comma follows it, elements that first define a local variable of the enclosing scope that is read after them before any later assignment to it (`[x = 1, x]`), since those reads would become method calls, and elements that hold the only reads in the enclosing block of one of its implicit parameters (`_1`..`_9`, `it`), since the block's parameters could change. Outputs identical to `visibility_removal` (`private %i[a b]` → `private %i[b]`) are deduplicated per file when both are active. |
| `hash_element_removal` | Each pair or double splat of a hash literal with two or more elements → removed, one at a time (e.g., `{a: 1, b: 2}` → `{b: 2}` / `{a: 1}`) | Covers explicit `{...}` hashes wherever they appear, including nested hashes, `"k" => v` and shorthand `k:` pairs, and double splats (`**h`), removing each element with its separating comma as `array_element_removal` does. Single-pair hashes are not mutated, even when `collection_empty` is disabled. Excludes empty hashes, keyword arguments and other hashes without braces (`foo(k: 1, j: 2)`, `[k: 1, j: 2]`), hash patterns (`in {k: 1, j: 2}`), and elements excluded for heredocs, local variable definitions, or implicit block parameters as in `array_element_removal`. |
| `collection_empty` | Non-empty array or hash literal → empty literal with the same delimiters (e.g., `[a]` → `[]`, `%w[a b]` → `%w[]`, `{a: 1}` → `{}`) | Covers the literals that `array_element_removal` and `hash_element_removal` cover, including single-element ones; nested literals are emptied one at a time. The result keeps the type (an `Array` or a `Hash`) and is a new, unfrozen object like the original. Line breaks between and within the elements and the comments between them are kept, so the lines after the literal do not move; a multi-line literal is one mutation spanning its lines, which a directive on its first or last line ignores. Excludes empty literals, arrays without brackets, keyword arguments and hashes without braces (an implicit hash in an array is emptied with the array), patterns and the literals in them as in `array_element_removal`, and literals that contain a heredoc or span the body of one opened earlier on their first line, that first define a local variable of the enclosing scope read after the literal before any later assignment to it, or that hold the only reads in the enclosing block of one of its implicit parameters (`_1`..`_9`, `it`), since the block's parameters could change. |
| `superclass_removal` | `class Foo < Bar` → `class Foo` | Removes the superclass specification (`< ...`) on `class` definitions, including one-line (`class Foo < Bar; end`), multi-line, and expression superclasses, preserving surrounding code and comments. Does not exclude `Object` or speculate equivalence. Skips classes without a superclass, superclasses containing heredocs, and `Class.new(...)` calls. |
| `mixin_removal` | `include` / `extend` / `prepend` declaration → removed | Removes independent receiverless calls with arguments directly inside `class`, `module`, or `class << ...` bodies (including implicit `begin`/`rescue`/`else`/`ensure`) and [concern blocks](#activesupportconcern-blocks), preserving surrounding code, semicolons, and comments. Excludes calls with explicit receivers (including `self.`), zero-argument calls, calls with blocks or block arguments, calls containing heredocs, expression sub-parts (e.g., `x = include M`, `include M if cond`), and calls inside methods, other blocks, or at top level. |
| `declaration_removal` | `alias_method` / `delegate` declaration → removed | Removes independent receiverless calls with arguments directly inside `class`, `module`, or `class << ...` bodies (including implicit `begin`/`rescue`/`else`/`ensure`) and [concern blocks](#activesupportconcern-blocks), preserving surrounding code, semicolons, and comments. Excludes the `alias` keyword, calls with explicit receivers, zero-argument calls, calls with blocks or block arguments, calls containing heredocs, expression sub-parts, and calls inside methods, other blocks, or at top level. |
| `attr_accessor` | `attr_reader` / `attr_writer` / `attr_accessor` declaration → removed; `attr_accessor` → `attr_reader`, `attr_writer` | Targets independent receiverless calls with arguments directly inside `class`, `module`, or `class << ...` bodies (including implicit `begin`/`rescue`/`else`/`ensure`) and [concern blocks](#activesupportconcern-blocks). Removes each declaration and additionally mutates `attr_accessor` separately into `attr_reader` and `attr_writer`. Excludes legacy `attr`, calls with explicit receivers, zero-argument calls, calls with blocks or block arguments, expression sub-parts (e.g., `private attr_reader :a`), calls inside methods, other blocks, or at top level, and removal (while keeping reader/writer swaps) when arguments contain heredocs. |
| `statement_removal` | Standalone call / attribute or index write / `<<` inside `def` → removed (e.g., `log.push(id)` in `def post(log, id); log.push(id); :ok; end`) | Removes one call statement at a time inside `def` when Prism parent context guarantees its value is discarded—non-last statements, tail statements inside `ensure`/`while`/`until`/`for` or `begin` with `else`, and branch tails inside non-tail control flow—including multiline calls, calls inside branches and blocks, attribute/index assignments (`obj.attr = v`, `obj.attr += 1`, `arr[i] = v`, `arr[i] \|\|= v`), and `<<`, while preserving surrounding code, semicolons, and comments. Excludes method/block/lambda return value candidates, condition/argument/receiver sub-expressions, `defined?(...)` operands, local/instance/class/global/constant/multiple assignments, calls that first define a local variable of the current scope read after them before any later assignment to it, or hold the only reads in the enclosing block of one of its implicit parameters (`_1`..`_9`, `it`), control structures themselves, `return`/`break`/`next` (and keyword forms such as `super`/`yield`), calls outside `def` (top level and class/module bodies), and removals that would cut across a heredoc boundary. Nested `def` bodies are analyzed in their own context without duplicate generation. |
| `rails_validation_removal` | Validation declaration in a Rails model → removed (e.g., `validates :name, presence: true`, `validate :check_owner`, `validates_each :a do ... end`), or `validate` modifier only (`validate def check; end` → `def check; end`) | Removes one declaration at a time—including its block and all options such as `if:` / `on:` (for mutating individual options, see `rails_validation_option`)—for `validates`, `validates!`, `validate`, `validates_with`, `validates_each`, `validates_associated`, and the standard Rails 8.1 helpers `validates_absence_of`, `validates_acceptance_of`, `validates_comparison_of`, `validates_confirmation_of`, `validates_exclusion_of`, `validates_format_of`, `validates_inclusion_of`, `validates_length_of`, `validates_size_of`, `validates_numericality_of`, `validates_presence_of`, and `validates_uniqueness_of`. Targets independent receiverless calls with a positional argument (an attribute, validator, or method name; `validate` may instead have a block) written directly in the body of a [Rails model](#rails-models-controllers-and-concerns) (including implicit `rescue`/`else`/`ensure`) or directly inside a concern's `included` block, preserving surrounding code, semicolons, and comments. When the only argument is a method definition (`validate def check ... end`, also when wrapped in parentheses), only `validate` is removed and the definition is kept; such calls with parentheses around the arguments or a block are not mutated. Excludes other names (including gem or custom `validates_*_of` helpers), calls with only options (keyword arguments or a trailing hash, such as other DSLs' `validates required: { ... }`) or without arguments, explicit receivers, expression sub-parts (e.g., `validates :a, presence: true if cond`), calls with a method definition anywhere else in their arguments (such as `if: def needs_name? = true`, including inside blocks and nested `class`, `module`, or `class << obj` bodies), calls whose arguments (or `&` block argument) assign a local variable of the class body—including pattern-matching and named-regexp captures, `rescue => e`, assignments inside blocks or lambdas that reach such a local, and assignments in the name, superclass, or receiver of a nested `class`, `module`, `class << obj`, or `def`—since later reads of it would become method calls (other side effects in arguments, such as constant, instance variable, or setter assignments and methods defined by calls like `define_method`, are removed with the declaration), declarations inside `with_options` or other blocks, methods, `class << self`, nested classes or modules, `class_methods` blocks, calls whose heredoc body continues after the call or that span the body of a heredoc opened earlier on their first line, and classes that are not recognized as models (such as plain Ruby DSLs and `ActiveModel::Validations` form objects). |
| `rails_validation_option` | `if:` / `unless:` / `on:` option on a Rails validation, or `scope:` on uniqueness → removed, one at a time; `on: :create` ↔ `on: :update` (e.g., `validates :email, uniqueness: { scope: :account_id }, on: :create` → without `, on: :create` / `on: :update` / `uniqueness: {}`) | Targets the same validation declarations in [Rails models](#rails-models-controllers-and-concerns) and concern `included` blocks as `rails_validation_removal`. Covers top-level keyword or trailing-hash `if:`, `unless:`, and `on:` options (plus top-level `scope:` on `validates_uniqueness_of`) and `if:`, `unless:`, `on:`, and `uniqueness` `scope:` inside `{ ... }` validator sub-hashes on `validates` and `validates!`, preserving symbol delimiters on `:create` ↔ `:update` swaps and emptying a single-key `{ ... }` sub-hash to `{}` (deduplicated with `collection_empty` when both are active). Excludes `nil`-valued options, boolean or numeric validator options already covered by `boolean` / `numeric_boundary` (such as `allow_nil: true`, `minimum: 3`), string or dynamic keys, and removals that contain a heredoc or cross one opened earlier on the line, define a method (`def`) or first define a local variable of the enclosing scope read after them before any later assignment to it, or hold the only reads in the enclosing block of one of its implicit parameters (`_1`..`_9`, `it`), since the block's parameters could change. |
| `rails_callback_removal` | Callback declaration in a Rails controller or model → removed (e.g., `before_action :authenticate, only: :show`, `skip_before_action :verify_authenticity_token`, `after_save :reindex`, `after_commit { ... }`), or the callback method only (`before_save def normalize; end` → `def normalize; end`) | Removes one declaration at a time—including its block, all named callbacks, and all options such as `only:` / `if:` / `on:` (for mutating individual options, see `rails_callback_option`). Removing a `skip_*_action` re-applies the callback it skipped. In [Rails controllers](#rails-models-controllers-and-concerns), targets `before_action`, `after_action`, `around_action` and their `prepend_` / `append_` / `skip_` forms; in [Rails models](#rails-models-controllers-and-concerns), targets `before_validation`, `after_validation`, `before_` / `around_` / `after_` + `save` / `create` / `update` / `destroy`, `after_commit`, `after_rollback`, `after_create_commit`, `after_update_commit`, `after_destroy_commit`, `after_save_commit`, `after_initialize`, `after_find`, and `after_touch`; directly inside a concern's `included` block, targets both sets. Targets independent receiverless calls with a positional argument (a method name, callback object, or lambda) or a block (`skip_*_action`, which ignores blocks, requires a positional argument) written directly in the class body (including implicit `rescue`/`else`/`ensure`), preserving surrounding code, semicolons, and comments. Method definitions and class-body locals in arguments and heredocs are handled as in `rails_validation_removal`: when the only argument is a method definition only the callback method is removed, and calls with other method definitions or class-body local assignments in their arguments, or whose heredoc bodies cross the call, are not mutated. Excludes `set_callback`, `skip_callback`, `define_model_callbacks` and the callbacks it defines (such as `before_publish`), other names (including removed APIs such as `before_filter` and the internal `before_commit`), model callbacks in controllers and action callbacks in models, calls with only options or without arguments or a block, explicit receivers, expression sub-parts (e.g., `before_action :a if cond`), declarations inside `with_options` or other blocks, methods, `class << self`, nested classes or modules, `class_methods` blocks, and classes that are not recognized as controllers or models (such as plain Ruby DSLs and `ActiveModel` form objects). |
| `rails_callback_option` | `only:` / `except:` / `if:` / `unless:` option on a controller callback, or `if:` / `unless:` / `on:` on a model callback → removed, one at a time; `only:` ↔ `except:`; `on: :create` ↔ `on: :update` (e.g., `before_action :authorize, only: :destroy, if: :api?` → without `, only: :destroy` / `except: :destroy` / without `, if: :api?`) | Targets the same controller and model callback declarations (including `skip_*_action` and concern `included` blocks) as `rails_callback_removal`. Expands Ruby 3.1+ punned shorthand keywords on key swaps (`only:` → `except: only`) while skipping `only:` ↔ `except:` swaps when both keys already appear on the same option list, and preserves symbol delimiters on `on: :create` ↔ `:update`. Excludes `nil`-valued options, `only:` / `except:` on model callbacks and `on:` on controller callbacks, string or dynamic keys, and removals excluded for heredocs, `def`, enclosing-scope locals, or implicit block parameters as in `rails_validation_option`. |
| `rails_scope_removal` | Named scope or default scope declaration in a Rails model → removed (e.g., `scope :published, -> { where(published: true) }`, `default_scope { where(deleted_at: nil) }`) | Removes one declaration at a time—including its body, its extension block (`scope :a, -> { ... } do ... end`), and options such as `all_queries:`. Removing a `scope` removes the class method it defines (calls to it raise `NoMethodError`); removing a `default_scope` removes its filter or ordering from every query on the model. Targets independent receiverless `scope` calls with exactly two arguments (a name and a body) and `default_scope` calls with a block or one body argument, written directly in the body of a [Rails model](#rails-models-controllers-and-concerns) (including implicit `rescue`/`else`/`ensure`) or directly inside a concern's `included` block, preserving surrounding code, semicolons, and comments. Method definitions and class-body locals in arguments and heredocs are handled as in `rails_validation_removal`: calls with method definitions or class-body local assignments in their arguments (methods defined in a scope's extension block do not count), or whose heredoc bodies cross the call, are not mutated. Excludes class methods defined with `def self.` (including an overridden `self.default_scope`), the `where`/`order` calls inside scope bodies and elsewhere, other names (such as `named_scope`), calls that Rails rejects or that do not register a scope—`scope` with a missing or extra argument, keyword arguments, or a hash, and `default_scope` without a block or body or with more than one body—splat arguments, explicit receivers, expression sub-parts (e.g., `scope :a, -> { all } if cond`), declarations inside `with_options` or other blocks (such as the routing `scope` in `routes.draw`), methods, `class << self`, nested classes or modules, `class_methods` blocks, and classes that are not recognized as models (such as plain Ruby query objects and controllers). |
| `rails_normalizes_removal` | `normalizes` declaration in a Rails model → removed (e.g., `normalizes :email, with: ->(e) { e.strip.downcase }` → removed) | Removes one receiverless `normalizes` declaration at a time when written directly in the body of a [Rails model](#rails-models-controllers-and-concerns) (including implicit `rescue`/`else`/`ensure`) or directly inside a concern's `included` block with at least one non-`Hash` attribute argument and a trailing keyword option list containing `with:` (or double splat), preserving surrounding code, semicolons, and comments. Method definitions, class-body local assignments, and heredocs are handled as in `rails_validation_removal`. Excludes calls missing attribute arguments or `with:`, explicit receivers, expression sub-parts, declarations inside blocks, methods, `class << self`, nested classes or modules, `class_methods` blocks, and classes not recognized as models. |
| `rails_ar_order` | `:asc` ↔ `:desc` / `"asc"` ↔ `"desc"` (case-preserving, including `:ASC` ↔ `:DESC`) and SQL `ASC` ↔ `DESC` in `order` / `reorder` arguments (e.g., `order(created_at: :desc)` → `order(created_at: :asc)`, `reorder(Arel.sql("score DESC NULLS LAST"))` → `reorder(Arel.sql("score ASC NULLS LAST"))`) | Applies to `order` and `reorder` calls without blocks anywhere in Ruby code (with any receiver, `&.`, or receiverless), inspecting keyword and hash values (including nested table hashes such as `order(posts: { id: :desc })`) and string or interpolated-string SQL fragments (including heredocs) passed directly or as the first argument of `Arel.sql(...)` (flipping `ASC` / `DESC` tokens only in SQL sort-direction positions before `,`, `)`, `NULLS`, or end of string while ignoring SQL comments, quoted identifiers/strings, column names like `desc`, and tokens immediately after `BY`, `AND`, `OR`, or `NOT`). Excludes calls with blocks, column-only arguments without an explicit direction (`order(:created_at)`), heredoc or interpolated direction strings in hashes (`order(id: <<~DIR)`), dynamic Arel method chains (`arel_table[:id].desc`), and other method names. |
| `rails_ar_query` | `where.not(...)` → `where(...)`; chained `.distinct` / `.distinct(value)` / `.unscoped` / `.limit(n)` / `.offset(n)` → removed (e.g., `User.unscoped.where.not(banned: true).distinct.limit(10)` → without `.unscoped` / `where(banned: true)` / without `.distinct` / without `.limit(10)`) | Applies to `.` and `&.` call chains without blocks anywhere in Ruby code: removes `.not` when called with arguments on an argument-less, block-less `where` receiver, and removes zero-argument `.unscoped`, zero- or single-positional-argument `.distinct`, and single-positional-argument `.limit(n)` / `.offset(n)` while preserving receiver AST structure and line layout across multi-line chains. Excludes receiverless calls, calls with blocks, keyword/splat/forwarding or extra arguments, `where(cond).not(...)`, and removals that cross heredocs, first define a local variable of the enclosing scope read after them before any later assignment to it, or hold the only reads in the enclosing block of one of its implicit parameters (`_1`..`_9`, `it`). |
| `rails_http_status` | Valid Rack / Rails HTTP status symbol on `head` or `status:` option → valid alternative status symbol, preserving delimiters (e.g., `render json: data, status: :created` → `status: :ok`, `head :ok` → `head :no_content`, `redirect_to url, status: :moved_permanently` → `status: :found`, `redirect_to url, status: :found` → `status: :see_other`) | Targets receiverless or `self.` calls to `head` (first status symbol argument, or `status:` hash as sole argument or after `nil`) and `status:` keyword/hash options on `render`, `redirect_to`, `redirect_back`, `redirect_back_or_to`, `send_data`, and `send_file` inside instance method (`def`) bodies (including blocks such as `respond_to` inside them) of [Rails controllers](#rails-models-controllers-and-concerns) and controller concerns (concerns in files under `app/controllers/`, directly in the module body or inside `included` blocks). Replaces non-redirect Rack/Rails status symbols (including `:not_modified`) with `:ok` (`:ok` itself becomes `:no_content`) and keeps `3xx` redirect symbols within `3xx` (`:found`, or `:see_other` when already `:found`). Excludes integer statuses (covered by `numeric_literal` / `numeric_boundary`), strings, variables, unknown symbols, non-`self` receivers, class/singleton methods (`def self.foo`, `class << self`), calls outside instance methods, methods defined inside another `def` or inside non-`included` blocks or lambdas (`class_methods`, `Class.new`, `->`), nested non-controller classes or modules, models, concerns outside `app/controllers/`, and non-controller classes. |

### Optional Mutators (`enabled_mutators`)

| Identifier | Transformations | Notes |
| --- | --- | --- |
| `alias_swap` | `map` ↔ `collect`, `select` ↔ `filter` | Replaces only the method name on call expressions (preserving arguments, blocks, safe navigation `&.`, receiverless calls, and hash/keyword shorthand keys such as `{ map: }` → `{ map: collect }`). Receiverless calls without parentheses (except argument-less `{ ... }` / `do ... end` blocks) get `self.` when a local variable or parameter with the replacement name is already defined in the enclosing lexical scope. Skips non-call syntax such as local variables, setters, and symbols; does not exclude calls by speculating receiver equivalence. |
| `find_detect_swap` | `find` ↔ `detect` | Replaces only the method name on call expressions (preserving arguments, blocks, safe navigation `&.`, receiverless calls, and hash/keyword shorthand keys such as `{ find: }` → `{ find: detect }`). Receiverless calls without parentheses (except argument-less `{ ... }` / `do ... end` blocks) get `self.` when a local variable or parameter with the replacement name is already defined in the enclosing lexical scope. Kept opt-in because `Enumerable#find` and `Enumerable#detect` are aliases while non-`Enumerable` receivers such as `ActiveRecord::FinderMethods#find` differ. Skips non-call syntax such as local variables, setters, and symbols. |
| `cardinality_swap` | `count` → `size` / `length`, `size` → `count` / `length`, `length` → `count` / `size` | Generates all 6 directions on call expressions, replacing only the method name (preserving arguments, blocks, safe navigation `&.`, receiverless calls, and hash/keyword shorthand keys such as `{ count: }` → `{ count: size }` / `{ count: length }`). Receiverless calls without parentheses (except argument-less `{ ... }` / `do ... end` blocks) get `self.` when a local variable or parameter with the replacement name is already defined in the enclosing lexical scope. Skips non-call syntax such as local variables, setters, compound assignments (`a.count += 1`), and symbols; does not exclude calls by speculating receiver equivalence. |
| `visibility_removal` | `private` / `protected` / `public` / `private_class_method` / `public_class_method` declaration → removed, one name at a time, or modifier only (e.g., `private` → removed, `private :a, :b` → `private :b` / `private :a`, `private def a; end` → `def a; end`) | Targets receiverless calls written as independent statements directly inside `class`, `module`, or `class << ...` bodies (including implicit `begin`/`rescue`/`else`/`ensure`) and [concern blocks](#activesupportconcern-blocks). Removes argument-less `private` / `protected` / `public` (including `private()`); removes statically named methods (symbols, non-heredoc strings, or a single array literal such as `[:a, :b]` / `%i[a b]`) one at a time, removing the whole declaration when only one name is given; and removes only the modifier when the sole argument is a `def` (`private def a`, `private_class_method def self.a`, with or without parentheses), keeping the definition and everything else inside the call's parentheses. Arguments wrapped in parentheses (`private (:a)`, `private (def a; end)`) are handled like the unwrapped form, and trailing commas are supported. In multi-line lists each removal changes only the removed name's line, so end-of-line directives and diff filtering select that name alone; where the separator cannot be removed on that line (for example, the first or last name of an unparenthesized call), the name is replaced by a neighbouring name from the same list (`private :a,` → `private :b,`), which has the same effect as removing it. Comments are kept. Excludes `module_function`, constant visibility (`private_constant`, `public_constant`), argument-less `private_class_method` / `public_class_method` and empty arrays (no effect), dynamic names (variables, interpolation, splats, and method calls such as `private attr_reader :a`), multiple or mixed `def` arguments, keyword and block arguments, explicit receivers, calls with blocks, expression sub-parts (e.g., `x = private :a`, `private :a if cond`), and calls inside methods, other blocks, or at top level. |
| `rails_persistence` | `save!` → `save`, `create!` → `create`, `update!` → `update`, `destroy!` → `destroy`, `find_or_create_by!` → `find_or_create_by`, `create_or_find_by!` → `create_or_find_by`, `first_or_create!` → `first_or_create` | Replaces only the method name on call expressions (preserving the receiver, arguments, blocks and block arguments, and safe navigation `&.`), so a failure that raised (`ActiveRecord::RecordInvalid`, `ActiveRecord::RecordNotDestroyed`) instead returns `false` or the unsaved record and the code after the call keeps running; with a valid record both forms behave the same. Applies to every call with these names, including services, jobs, and code outside Rails, without looking at the receiver's class or the [Rails model](#rails-models-controllers-and-concerns) context. Receiverless calls without parentheses (except argument-less `{ ... }` / `do ... end` blocks) get `self.` when a local variable or parameter with the shortened name is already defined in the enclosing lexical scope (`save!` → `self.save`, `update! name: x` → `self.update name: x`), because a bare `save` would otherwise read that local variable or reparse its arguments; when no such local is in scope or parentheses are present, only the name changes (`save!` → `save`, `create!(x)` → `create(x)`). When the name is written directly against the next token (`save!if cond`, `user.save!x`), a space is inserted so the shortened name stays a separate token (`save if cond` or `self.save if cond`, `user.save x`). Excludes method definitions, `alias` / `alias_method`, symbols and strings (`send(:save!)`, `method(:save!)`, `&:save!`), and other names such as `find_by!`, `reset!`, `insert!`, `upsert!`, and the non-bang forms themselves. |
| `argument_removal` | Each argument of a call → removed, one at a time (e.g., `notify(user, :welcome, retries: 3)` → `notify(:welcome, retries: 3)` / `notify(user, retries: 3)` / `notify(user, :welcome)`, `super(a)` → `super()`) | Targets method calls (receiverless, with a receiver, `&.`, `::`, or `.()`, with or without parentheses and blocks), explicit `super(...)` / `super a`, and `yield`. Removes each positional argument (including the only one; an explicit hash `{ ... }` counts as one) and each keyword argument (including shorthand `k:` and `"k" => v`) together with its separating comma, keeping the other arguments, block arguments, blocks, line breaks, and comments. Removing the only argument keeps the call a call with no arguments: `foo a` → `foo()`, `super a` → `super()` (a bare `foo` would read a local variable named `foo`, and a bare `super` would pass the method's own arguments). In calls without parentheses, removing the first argument wraps the rest in parentheses (`foo a, b` → `foo(b)`), because the argument that becomes first could read differently right after the name (when `foo` is a local variable, `foo *r` multiplies it and `foo [1]` indexes it; `foo {k: 1}` does not parse) and a multi-line list would lose the comma that continues it; the same applies when a shorthand keyword, an anonymous splat, or an endless range would be left last (`foo a, k:, j: 1` → `foo(a, k:)`, `foo *, a` → `foo(*)`, `foo 1.., a` → `foo(1..)`), since it would take the next line as its value or operand. Such a mutation spans from the method name to the last argument. Elsewhere, removing an argument on a line of its own inside parentheses changes only that line (the comma before it stays as a trailing comma, except in `yield`, which takes none); without parentheses, removing the last argument when code follows it on its line joins that code to the previous argument's line (`raise E,\n  "m" if c` → `raise E if c`), unless a heredoc body lies between them. Excludes splats (`*a`, `**h`), block arguments (`&b`), and `...` forwarding themselves (other arguments of such calls are still removed); operator calls (`a + b`, `a.+(b)`), setters (`a.b = c`), and index access (`a[1]`, `a[1] = 2`); implicit `super`; arguments that contain a heredoc or span the body of a heredoc opened earlier on their line; arguments that first define a local variable of the call's scope (`foo(x = 1)`, named regexp captures, pattern matches) that is read after them before any later assignment to it, since those reads would become method calls; and arguments that hold the only reads in the enclosing block of one of its implicit parameters (`_1`..`_9`, `it`), since the block's parameters could change. A comma that cannot be told apart from text in a heredoc body (after a line opening a heredoc) is not removed; `<<` followed by a letter, digit, `_`, `~`, `-`, or a quote counts as opening one, even in a string or comment, while a shift such as `list << x` does not. |
| `argument_swap` | Each pair of positional arguments → swapped, once per pair (e.g., `transfer(from, to, amount)` → `transfer(to, from, amount)` / `transfer(amount, to, from)` / `transfer(from, amount, to)`) | Covers the same calls as `argument_removal` and swaps every pair of positional arguments, including non-adjacent ones; an explicit hash `{ ... }` counts as one positional argument. Keyword arguments are never swapped, and splats, block arguments, `...`, blocks, and the text between the two arguments (commas, line breaks, comments) stay in place. Pairs with the same text are skipped. In calls without parentheses, a swap involving the first argument wraps the arguments in parentheses (`foo a, b` → `foo(b, a)`) for the same reasons as `argument_removal`. Excludes the calls `argument_removal` excludes, arguments that contain a heredoc or span the body of a heredoc opened earlier on their line, and pairs that would reorder a local variable first defined within the swapped range ahead of a bare method call or implicit `it` parameter of the same name (including inside nested blocks, e.g., `foo(items.map { x }, x = 1)`, `foo(items.map { it }, it = 1)`) or leave a read (including compound assignment) of such a variable without a preceding definition of it in an earlier argument or earlier in the same argument (e.g., `foo(x = 1, x)`, `foo(x = 1, x += 2)`, `foo(a, x ||= 1)`). |
| `symbol_literal` | Symbol used as a value → `:__rbymtnts__`, one at a time, keeping its delimiters (e.g., `state == :paid` → `state == :__rbymtnts__`, `%i[draft paid]` → `%i[__rbymtnts__ paid]`, `:"to do"` → `:"__rbymtnts__"`, `%s(x)` → `%s(__rbymtnts__)`) | Covers plain, quoted, and operator symbols (`:a`, `:"a b"`, `%s(a)`, `:+`, `:a?`, `:@a`) wherever they are values—return values, comparisons and `when` / `in` values, assignments, constants, default parameters, array elements (including `%i` and the plain elements of `%I`, which get no colon), hash values (`{k: :v}`, `:k => :v`, keyword argument values such as `if: :admin?` or `dependent: :destroy`), receivers, interpolations, and ordinary call arguments (including index access such as `params[:id]`), so a test that only checks for a `Symbol` survives while one that compares the value detects it. When an operator symbol is followed directly by a character that would join the new name (`:+if c`, `c ? :+: d`), a space is inserted after it. Excludes hash keys (`{k: 1}`, `{:k => 1}`, `{"k": 1}`, hash pattern keys) and keyword names, `&:name`, `alias` and `undef` names, interpolated symbols (`:"a#{b}"`, interpolated `%I` elements), symbols whose value is already `__rbymtnts__`, and the name positions of these calls, recognized by name only: the first positional argument of `send`, `__send__`, `public_send`, `try`, `try!`, `respond_to?`, `method`, `public_method`, `singleton_method`, `instance_method`, `public_instance_method`, `define_method`, `define_singleton_method`, `method_defined?`, `public_method_defined?`, `private_method_defined?`, `protected_method_defined?`, `instance_variable_get` / `_set` / `_defined?`, `remove_instance_variable`, `class_variable_get` / `_set` / `_defined?`, `remove_class_variable`, `const_get`, `const_set`, `const_defined?`, `const_source_location`, `remove_const`, `autoload`, `autoload?`, `local_variable_get` / `_set` / `_defined?`, `delegate_missing_to`, `to_enum`, `enum_for`, `run_callbacks`, `reset_callbacks`, `trace_var`, `untrace_var`, `redefine_method`, `redefine_singleton_method`, `silence_redefinition_of_method`, `remove_possible_method`, and `remove_possible_singleton_method`; every positional argument, every element of an array literal given as one (splatted or not), and every element of an array literal used as a hash key (Forwardable's `delegate [:size, :each] => :@items`), of `attr`, `attr_reader`, `attr_writer`, `attr_accessor`, `private`, `public`, `protected`, `module_function`, `private_class_method`, `public_class_method`, `private_constant`, `public_constant`, `deprecate_constant`, `alias_method`, `remove_method`, `undef_method`, `ruby2_keywords`, `def_delegator(s)`, `def_instance_delegator(s)`, `def_single_delegator(s)`, `delegate`, `instance_delegate`, `single_delegate`, `class_attribute`, `mattr_reader` / `_writer` / `_accessor`, `cattr_reader` / `_writer` / `_accessor`, `thread_mattr_*` / `thread_cattr_*` (`_reader`, `_writer`, `_accessor`), `attr_internal` (and `_reader`, `_writer`, `_accessor`), `alias_attribute`, `define_callbacks`, `define_model_callbacks`, `define_attribute_methods`, `config_accessor`, `deprecate`, `Struct.new`, and `Data.define` (`Struct` and `Data` written as constants, relative or `::`-prefixed); every positional argument of `set_callback` and `skip_callback` except a callback kind (`:before`, `:after`, `:around`) in the second position; and the last positional argument of `inject` / `reduce` without a block (`reduce(0, :+)`). These apply with any receiver or none, and an argument in parentheses around a single expression (`private (:a)`) counts as that expression; the arguments after a first-position name (`send(:a, :b)` → `:b`), keyword and hash values (`to: :owner`, `=> :@items`), and callback kinds remain values. In the body of a [Rails model](#rails-models-controllers-and-concerns), receiverless declarations written directly there also keep their names: the first positional argument of `scope`, `belongs_to`, `has_one`, `has_many`, `has_and_belongs_to_many`, `has_one_attached`, `has_many_attached`, `has_rich_text`, `attribute`, `enum`, `serialize`, `store`, `composed_of`, `delegated_type`, `has_secure_password`, `has_secure_token`, and `generates_token_for`, and every positional argument (with the elements of array literals, as above) of the validations and model callbacks that `rails_validation_removal` and `rails_callback_removal` target, `store_accessor`, `attr_readonly`, `normalizes`, `encrypts`, and `accepts_nested_attributes_for`; in a Rails controller, the first positional argument of `layout` and every positional argument of the action callbacks (including `skip_*_action`), `helper_method`, and `helper`; directly inside a [concern's `included` block](#activesupportconcern-blocks), both. Other DSLs, these names elsewhere (classes not recognized as models or controllers, `class_methods` blocks, nested blocks such as `with_options`, explicit receivers, methods), and the option values of all of them are not guessed and are mutated as values. |
| `rails_association_dependent` | `dependent:` symbol option on `has_many` / `has_one` / `belongs_to` in a Rails model → removed, and replaced with valid macro-specific alternatives keeping delimiters (e.g., `has_many :posts, dependent: :destroy` → without `, dependent: :destroy` / `:delete_all` / `:nullify`) | Targets receiverless `has_many`, `has_one`, and `belongs_to` declarations (with 1–2 non-`Hash` positional arguments) written directly in the body of a [Rails model](#rails-models-controllers-and-concerns) or concern `included` block. Replaces valid symbols with valid alternatives for that macro (`has_many`: `:destroy` → `:delete_all` / `:nullify`, `:delete_all` → `:destroy` / `:nullify`, `:nullify` → `:destroy` / `:delete_all`, `:restrict_with_exception` ↔ `:restrict_with_error` + `:destroy`, `:destroy_async` → `:destroy` / `:nullify`; `has_one`: same with `:delete` instead of `:delete_all`; `belongs_to`: `:destroy` ↔ `:delete`, `:destroy_async` → `:destroy` / `:delete`), skipping `:destroy_async` when `ensuring_owner_was:` is present. Excludes `has_and_belongs_to_many`, invalid/boolean/`nil`/non-symbol `dependent:` values, removals crossing a heredoc opened earlier on the line, and classes not recognized as models. |
| `method_chain_removal` | Chained zero-argument homomorphic transformation method (`.compact`, `.uniq`, `.flatten`, `.reverse`, `.sort`, `.strip`, `.lstrip`, `.rstrip`, `.chomp`, `.chop`, `.downcase`, `.upcase`, `.capitalize`, `.swapcase`, `.compact_blank`, `.squish`, `.presence`) → removed (e.g., `name.strip.downcase` → `name.downcase` / `name.strip`) | Applies to `.` and `&.` calls with an explicit receiver and no arguments or block (including single-step and multi-line chains), preserving receiver AST structure and line layout. Excludes receiverless calls, calls with arguments or blocks, `.squish` directly on a heredoc receiver, and removals that cross heredocs or alter surrounding AST structure. |

### Rails Models, Controllers, and Concerns

Rails-aware mutators (`rails_validation_removal`, `rails_validation_option`, `rails_callback_removal`, `rails_callback_option`, `rails_scope_removal`, `rails_normalizes_removal`, `rails_http_status`, `symbol_literal`, and `rails_association_dependent`) judge each `class` from the superclass constant path written in its own `class` definition (with or without a leading `::`) and its file path, without reading other files or resolving enclosing `module` namespaces or constant aliases (`rails_ar_order`, `rails_ar_query`, and `rails_persistence` match method calls anywhere without checking class context):

- **Rails models**: Classes directly inheriting from `ApplicationRecord` or `ActiveRecord::Base`. Custom or indirect model base classes (`class Admin < User`, `class Widget < BaseRecord`) are not treated as models.
- **Rails controllers**: Classes directly inheriting from `ApplicationController`, `ActionController::Base`, `ActionController::API`, or any constant path listed in `rails_controller_superclasses` (in any file path, matching the literal path after `<`—so `module Api; class UsersController < Base` writes `Base`, not `Api::Base`), as well as classes in files under `app/controllers/` whose direct superclass is a static constant path ending in `Controller` (such as `class Api::V1::FiltersController < Api::BaseController`). Classes outside `app/controllers/` inheriting from unlisted `*Controller` base classes, and classes under `app/controllers/` inheriting from non-`*Controller` base classes not listed in `rails_controller_superclasses` (such as `ActionController::Metal`), are not treated as controllers.

Classes nested inside a model or controller are judged by their own superclass.

### `ActiveSupport::Concern` Blocks

`mixin_removal`, `declaration_removal`, `attr_accessor`, and `visibility_removal` also mutate declarations written directly inside the `included do ... end` and `class_methods do ... end` blocks of a concern, producing the same changes as for declarations in a class body. `rails_validation_removal`, `rails_validation_option`, `rails_callback_removal`, `rails_callback_option`, `rails_scope_removal`, `rails_normalizes_removal`, and `rails_association_dependent` mutate declarations directly inside `included` blocks only, as `class_methods` blocks define class methods rather than declare on the including class; the classes that include the concern are not looked up, so this applies even when a concern is included only by non-model classes, and `rails_callback_removal` and `rails_callback_option` target both controller and model callbacks there (`rails_http_status` mutates instance methods defined directly in a concern under `app/controllers/` or directly inside its `included` blocks):

```ruby
module Trackable
  extend ActiveSupport::Concern

  included do
    include Auditable          # mixin_removal: removed
    attr_accessor :tag         # attr_accessor: removed, or -> attr_reader / attr_writer
    validates :tag, presence: true # rails_validation_removal: removed
    after_save :touch_owner    # rails_callback_removal: removed
    scope :tagged, -> { where.not(tag: nil) } # rails_scope_removal: removed
  end

  class_methods do
    def build; new; end
    private :build             # visibility_removal (when enabled): removed
  end
end
```

A module is treated as a concern only when its own body calls `extend ActiveSupport::Concern` (or `extend ::ActiveSupport::Concern`) before those blocks. Only receiverless `included` / `class_methods` calls without arguments and with a `do ... end` or `{ ... }` block (including block parameters and implicit `rescue`/`else`/`ensure`) are recognized. Each mutator keeps its own target and exclusion rules inside the blocks.

Within those blocks, `def foo` inside `included` resolves `method_scope` to `Mod#foo` and `def bar` inside `class_methods` resolves `method_scope` to `Mod.bar` (so both can be targeted by `ignore: method:` rules and matched in JSON output). Singleton definitions (`def self.baz`, `class << self`), relative nested classes/modules, and methods inside nested dynamic blocks remain `nil`.

The judgment uses only what the file itself writes: other concern hooks such as `prepended do ... end`, same-name blocks in modules without that `extend` (or with it after the block), constant aliases (`Concern = ActiveSupport::Concern; extend Concern`), classes, `included(base)`, calls with receivers, blocks nested inside the concern blocks (such as `with_options do ... end`), methods, and nested classes or modules (which are judged on their own) are not treated as concern blocks. Other files are not read and the application is not loaded.

## Development

Requires Ruby `>= 3.3.0` and [mise](https://mise.jdx.dev/). The Ruby version used for development is pinned in `.tool-versions`.

```bash
mise install               # install Ruby, hk, and Git hooks
bin/setup                  # install gems and RBS signatures of dependencies
bundle exec rake           # run Minitest, Standard, and Steep
bundle exec exe/rbymtnts   # run mutation tests against rbymtnts itself (uses .rbymtnts.yml)
```

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
