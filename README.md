# rbymtnts

Runner-agnostic, [Prism](https://ruby.github.io/prism/)-based mutation testing for Ruby (`>= 3.3.0`).

`rbymtnts` mutates Ruby source files and the Ruby in [ERB templates](#erb-templates) in isolated temporary copies of your project and runs your existing test command (Minitest, RSpec, or any shell command) against each mutant—leaving your working tree untouched. It supports full and Git-diff runs, parallel workers, YAML and inline comment ignores, and `text` / `json` / `jsonl` output, with only `prism (>= 1.5.2, < 3)` and the Ruby standard library as runtime dependencies.

## Installation

Requires Ruby `>= 3.3.0`. `rbymtnts` is not published on RubyGems.org; install it from GitHub by pinning a commit SHA in your `Gemfile` (omit `ref:` to track `main`):

```ruby
group :development, :test do
  gem "rbymtnts", github: "gin0606/rbymtnts", ref: "<commit-sha>", require: false
end
```

```bash
bundle install
```

## Quick Start

Create a `.rbymtnts.yml` at the project root:

```yaml
test_command: bundle exec rake test
```

Run mutation testing:

```bash
bundle exec rbymtnts
```

Or pass `--test-command` directly without a config file:

```bash
bundle exec rbymtnts --test-command "bundle exec rspec" app/models/user.rb
```

Each worker runs `test_command` in a clean Bundler environment (`Bundler.with_unbundled_env`), so include `bundle exec` when your project uses Bundler. Before testing mutations, `rbymtnts` runs a baseline test pass on every worker; if any baseline fails or times out, execution stops with exit code `2`.

To run only the tests that cover each source file, see [Test Commands per File](#test-commands-per-file-test_commands).

Some projects need extra setup:

- Bundler settings in `.bundle/config`, such as `BUNDLE_WITHOUT`: [Local Bundler Settings](#local-bundler-settings-bundle_without)
- Gems installed into local `vendor/bundle`: [Projects Using Local `vendor/bundle`](#projects-using-local-vendorbundle-bundleconfig)
- Assets read from `node_modules`: [Tests Depending on `node_modules`](#tests-depending-on-node_modules)
- Slow baseline in an app using Bootsnap: [Sharing the Bootsnap Cache](#sharing-the-bootsnap-cache-bootsnap_cache_dir)

## Usage

```bash
# Run all mutations configured in .rbymtnts.yml
bundle exec rbymtnts

# Target specific files, line ranges, directories (recursively **/*.rb and **/*.erb), or glob patterns
bundle exec rbymtnts lib/my_gem/parser.rb lib/my_gem/models
bundle exec rbymtnts lib/my_gem/parser.rb:10-40 lib/my_gem/parser.rb:85

# Diff mode: lines changed since merge-base with main (including uncommitted and untracked files)
bundle exec rbymtnts --base main

# Diff mode: uncommitted changes only (staged, unstaged, and untracked files)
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

# Stream each completed mutation result to a JSONL file (independent of --format)
bundle exec rbymtnts --output-jsonl results.jsonl

# Run with 4 parallel workers and a custom timeout
bundle exec rbymtnts -j 4 --timeout 15
```

- **`stdout`**: final mutation report (`text` or `json`) or `--list` output.
- **`stderr`**: real-time progress logs (omitted under `--list`), warnings, and errors.

## CLI Options

```text
Usage: rbymtnts [options] [PATH ...]
```

Positional `[PATH ...]` arguments accept files (optionally with `:LINE` or `:START-END`), directories (`**/*.rb` and `**/*.erb`), or glob patterns within the project root, overriding `paths` in `.rbymtnts.yml`.

| Option | Default | Description |
| --- | --- | --- |
| `-c, --config PATH` | `.rbymtnts.yml` | Config file path. Missing default file falls back to defaults; missing explicit path fails with exit code `2`. |
| `--test-command COMMAND` | — | Test command for all files; overrides `test_command` and `test_commands` in config. Required unless either is set in config or `--list` is used. |
| `-j, --jobs N` | `1` | Parallel worker count (integer `>= 1`); overrides `jobs` in config. |
| `--timeout SECONDS` | auto | Per-command timeout in seconds (positive number; also applies to baseline runs when explicitly set). Overrides `timeout` in config. Defaults to `max(baseline_duration * 5.0, 30.0)`. |
| `--format FORMAT` | `text` | Output format: `text` or `json`. |
| `--include-output` | `false` | Include truncated `stdout_excerpt` and `stderr_excerpt` (up to 4,096 bytes each) in `--format json` and `--output-jsonl`. |
| `--show-ignored` | `false` | Include `"ignored_mutations"` in `--format json` and `--list --format json`. Rejected (exit code `2`) with `--format text`. |
| `--output-jsonl PATH` | — | Stream results as JSON Lines to `PATH` (overwriting existing file). Cannot be combined with `--list`. |
| `--only-ids-file PATH` | — | Restrict active mutations (after ignore rules) to 64-char lowercase hex IDs listed in `PATH` (`-` for `stdin`). Works with `--list` and normal runs. |
| `--base REF` | — | Mutate only lines changed since `merge-base` with `REF` (including uncommitted and untracked files). Mutually exclusive with `--uncommitted`. |
| `--uncommitted` | `false` | Mutate only uncommitted changes (staged, unstaged, and untracked files). Mutually exclusive with `--base`. |
| `--list` | `false` | List generated mutations without running tests. |
| `-v, --version` | — | Show version. |
| `-h, --help` | — | Show help message. |

### Targeting Line Ranges & Mutation IDs

- **Line ranges (`PATH:LINE` / `PATH:START-END`)**: Supported in CLI `[PATH ...]` only (rejected with exit code `2` in `.rbymtnts.yml` `paths`).
  - Multiple ranges for the same file are unioned; mixing a range with a full-file path, directory, or glob covering that file targets the whole file.
  - Combined with `--base` or `--uncommitted`, the effective range is the intersection with changed lines (untracked files match all lines; disjoint ranges yield `0` mutations).
  - Line ranges on directories/globs, reversed ranges (`20-10`), line numbers `<= 0`, or malformed syntax fail with exit code `2`.
- **Mutation ID filtering (`--only-ids-file PATH`)**: Applies to active mutations after ignore rules, in both `--list` and normal runs.
  - Trims leading/trailing spaces, tabs, and `\r`; ignores blank lines and `#` comments; deduplicates IDs; empty/comment-only input selects `0` mutations. Missing files, directories, unreadable inputs, or lines not matching `/^[0-9a-f]{64}$/` fail with exit code `2`.
  - If any requested IDs do not match active mutations, `rbymtnts` warns once on `stderr` with the unmatched count right after discovery, before running the baseline or writing output.

## Exit Codes

| Code | Meaning |
| --- | --- |
| `0` | All active mutations detected (`0` survived; both `killed` and `timeout` count as detected), `0` active mutations generated, or `--list` / `--version` / `--help` succeeded. |
| `1` | One or more mutations survived. |
| `2` | Execution error (invalid CLI args/config, missing `test_command`, target file without a test command, invalid comment directive, baseline failure/timeout, write/cleanup failure, or Git error). |
| `141` | `stdout` pipe closed early (`128 + SIGPIPE`); exits silently without printing `Error:` to `stderr`. |

On `SIGINT` or `SIGTERM`, `rbymtnts` terminates active worker process groups, cleans up temporary workspaces, and exits with `128 + signal_number` (`130` for `SIGINT`, `143` for `SIGTERM`). With `--output-jsonl`, cancellation stops once the summary write begins (see [Streaming JSONL Output](#streaming-jsonl-output)). If removing a temporary workspace fails, cleanup continues for remaining workers; normal runs exit `2`, while signal interrupts preserve the signal exit status.

### Score & Timeouts

Mutation score is `(killed + timeout) / total * 100`, rounded to 2 decimal places (`100.00%` when `total == 0`). `ignored` mutations are excluded from `total` and the score. `timeout` results are reported separately from `killed` in `text` and `json` output.

Mutant timeouts count as detected because mutations such as infinite loops prevent the suite from finishing. Since a timeout cannot distinguish an infinite loop from a slow test run, `rbymtnts` prints a warning to `stderr` whenever any mutation times out so you can re-run with a higher `--timeout` to verify. Baseline timeouts fail with exit code `2`. To avoid waiting on a known infinite-loop mutation, exclude it with a [comment directive](#ignoring-mutations-with-comments) (counted under `ignored`).

### JSON Output

`--format json` writes a JSON object to `stdout`:

- `rbymtnts_version`: `String`
- `summary`: `{ "total", "killed", "survived", "timeout", "ignored", "score" }`
- `baseline_duration`: seconds (`Float` or `null` when `total == 0`)
- `timeout_seconds`: effective per-mutant timeout in seconds (`Float` or `null` when `total == 0` and unconfigured)
- `test_commands` (only when [`test_commands`](#test-commands-per-file-test_commands) is in effect): array of `{ "test_command", "file_paths", "baseline_duration", "timeout_seconds" }`, one per distinct command that was run. The top-level `baseline_duration` and `timeout_seconds` are then the longest of these.
- `file_digests`: map of UTF-8 scrubbed relative file path to lowercase SHA-256 hex digest of raw source bytes (fails with exit code `2` if distinct paths collide after scrubbing)
- `mutations`: array of objects with:
  - **Definition fields**: `id`, `file_path`, `start_line`, `end_line`, `mutator`, `method_scope`, `original`, `replacement`, `before_lines`, `after_lines`. `id` is the 64-char lowercase SHA-256 hex of ASCII-8BIT `"v1\0" + file_path + "\0" + mutator + "\0" + start_offset + "\0" + end_offset + "\0" + replacement_bytes` (raw relative path bytes, 0-based decimal byte offsets, raw replacement bytes), stable across `-j` and unrelated target files.
  - **Execution fields**: `status` (`"killed"`, `"survived"`, or `"timeout"`), `duration` (`Float`), `exit_status` (`Integer` or `null`), `termsig` (`Integer` or `null`).
  - **Optional output fields** (`--include-output` only): `stdout_excerpt`, `stderr_excerpt` (UTF-8 scrubbed `String`, capped at 4,096 bytes; longer output uses head+tail truncation—up to 1,024 leading bytes + `\n... [truncated] ...\n` + trailing bytes within 4,096 bytes—on UTF-8 character boundaries).
- `ignored_mutations` (`--show-ignored` only): array of length `summary.ignored`, deduplicated per file by `mutated_bytes` SHA-256 (excluding mutations that also exist as active mutations, keeping the first reached ignored mutation per key). Each entry has the definition fields plus:
  - `ignore_source`: `"disabled_mutator"`, `"config_ignore"`, or `"inline_directive"` (precedence: `disabled_mutator` > first matching `config_ignore` > `inline_directive`)
  - `ignore_reason`: trimmed `-- <reason>` text for `inline_directive`, or `null`
  - `ignore_rule_index`: 0-based index into `.rbymtnts.yml` `ignore` (`"config_ignore"` only)
  - `directive_line`: 1-based line of the matching `# rbymtnts:` comment (`"inline_directive"` only)

`--list --format json` writes `{ "total", "ignored", "mutations" }` (plus `"ignored_mutations"` with `--show-ignored`), with definition fields only.

### Streaming JSONL Output

`--output-jsonl PATH` streams compact JSON lines to `PATH` (independent of `--format`; incompatible with `--list`). `PATH` is opened in binary overwrite mode (`"wb"`) at startup; open or write errors (`IOError` / `SystemCallError`) fail the run with exit code `2`.

Records (each flushed immediately under a mutex):

- `header` (once after discovery): `{ "type": "header", "schema_version": 1, "rbymtnts_version": "...", "file_digests": { ... } }`
- `mutation` (once per completed mutation, in completion order: grouped by command with `test_commands`, and interleaved across workers under `-j 2+`): `{ "type": "mutation", ... }` with the same definition, execution, and optional `--include-output` fields as `--format json`
- `summary` (once on normal completion, including `0` active mutations): `{ "type": "summary", "total", "killed", "survived", "timeout", "ignored", "score", "baseline_duration", "timeout_seconds" }`, plus `"test_commands"` under the same condition as `--format json`

On baseline failure, `PATH` contains only `header` (with `test_commands`, a baseline that fails [when a worker switches commands](#test-commands-per-file-test_commands) leaves the `mutation` records completed so far). On `SIGINT`/`SIGTERM` before the summary write begins, `PATH` contains only `header` and completed `mutation` records (0 bytes if interrupted during discovery); once the summary write starts, signals are ignored through file close and the normal result and exit code are kept.

## Configuration (`.rbymtnts.yml`)

Unknown keys fail with exit code `2`.

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `test_command` | String | — | Shell command run in each worker workspace. Required unless `--test-command`, `test_commands`, or `--list` is given. |
| `test_commands` | Array of Mappings | `[]` | Test commands for specific files (see [below](#test-commands-per-file-test_commands)). Ignored when `--test-command` is given. |
| `paths` | Array of Strings | `**/*.rb` and `**/*.erb` in `lib` and `app` (for existing dirs) | Target files, directories, or globs. Overridden by CLI `[PATH ...]`. Line-range syntax is not supported here. |
| `exclude` | Array of Strings | `[]` | Patterns excluded from mutation generation (still copied into worker workspaces). |
| `jobs` | Integer (`>= 1`) | `1` | Parallel worker count (capped at active mutation count). Overridden by `-j` / `--jobs`. |
| `timeout` | Positive Number | auto (`max(baseline * 5.0, 30.0)`) | Per-command timeout in seconds (also applied to baseline runs). Overridden by `--timeout`. |
| `copy_exclude` | Array of Strings | `[.git, tmp, log, node_modules, .bundle, vendor/bundle, .axon]` | Extra patterns (matching dotfiles) skipped when copying workspaces and excluded from discovery. Always merged with defaults (even `copy_exclude: []` keeps the defaults). |
| `enabled_mutators` | Array of Strings | `[]` | Opt-in mutators added to the default set. Overlap with `disabled_mutators` or unknown names fail with exit code `2`. |
| `disabled_mutators` | Array of Strings | `[]` | Mutators disabled globally. Disabling an unselected opt-in mutator is allowed. |
| `rails_controller_superclasses` | Array of Strings | `[]` | Extra constant paths (e.g. `Api::Base`, `ActionController::Metal`; leading `::` normalized) recognized as [Rails controller](#rails-models-controllers-and-concerns) base classes in any file path. Invalid paths fail with exit code `2`. |
| `ignore` | Array of Mappings | `[]` | Fine-grained ignore rules (see below). |

### Test Commands per File (`test_commands`)

Use `test_commands` to run only the relevant tests for each mutated file in a single run:

```yaml
test_command: bundle exec rspec # for files that no rule applies to
test_commands:
  - path: app/models/user.rb
    test_command: bundle exec rspec spec/models/user_spec.rb spec/requests/users_spec.rb
  - path: app/**/*.rb
    test_file: spec/%{name}_spec.rb
    test_command: bundle exec rspec %{test_file}
  - path: app/**/*.erb # app/views/users/show.html.erb -> spec/views/users/show.html.erb_spec.rb
    test_file: spec/%{name}.erb_spec.rb
    test_command: bundle exec rspec %{test_file}
```

- `path` (required): Relative file path, directory prefix, or glob within the project root.
- `test_command` (required): Shell command to run for mutations in those files.
- `test_file`: Relative path of a test file or directory. The rule applies only to source files whose `test_file` exists.

The first rule that applies to a file is used, then the top-level `test_command`. If neither gives a command for a file with active mutations, the run stops with exit code `2` before the baseline and lists those files. Without a top-level `test_command`, the rules must therefore cover the [ERB templates](#erb-templates) as well.

Placeholders (unknown `%{...}` names fail with exit code `2`):

| Placeholder | Value for `app/models/user.rb` with `path: app/**/*.rb` |
| --- | --- |
| `%{file}` | `app/models/user.rb` |
| `%{name}` | `models/user` (`views/users/show.html` for `app/views/users/show.html.erb` with `path: app/**/*.erb`): the path without its last extension, relative to the directories before the first glob in `path` (or relative to `path` itself when it is a directory; just the base name when it is a file) |
| `%{test_file}` | The expanded `test_file` (in `test_command` only) |

Values are escaped for the shell, so do not put quotes around placeholders in `test_command`.

Baselines and timeouts:

- Files that resolve to the same command share its baseline.
- Before testing mutations, every distinct command runs once, spread across the workers, and every worker runs at least one.
- Each time a worker switches to the mutations of another command, it runs that command's baseline again (limited by the longest timeout so far). If a command passes on its own but its baseline fails here, another command probably left something behind in that worker's environment, such as database rows or files outside the mutated source.
- Any baseline failure stops the whole run with exit code `2`.
- Unless `timeout` is set, each command gets its own timeout from its longest baseline so far. A slower baseline during the run raises it for later mutations; reports show the final (longest) value.

### Ignore Rules (`ignore`)

Each entry must specify at least one key. Keys within a rule combine with **AND**; rules combine with **OR**.

- `path`: Relative file path, directory prefix, or glob within the project root.
- `method`: Statically resolved method scope—instance (`Foo::Bar#baz`), singleton (`Foo::Bar.baz`), top-level (`#helper`), or directly inside an [`ActiveSupport::Concern`](#activesupportconcern-blocks) `included` (`Mod#foo`) or `class_methods` (`Mod.bar`) block.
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

Each worker's baseline and mutant runs receive:

- `RBYMTNTS_WORKER`: 1-based worker number (`"1"`, `"2"`, ...), always set.
- `TEST_ENV_NUMBER`: Set **only when `jobs > 1`**, following `parallel_tests`—`""` for worker `1`, `"2"` for worker `2`, `"3"` for worker `3`, etc.

For a Rails app using separate test databases per worker:

1. Parameterize `config/database.yml`:

   ```yaml
   test:
     <<: *default
     database: myapp_test<%= ENV["TEST_ENV_NUMBER"] %>
   ```

2. Prepare each worker's database (example for `jobs: 2`):

   ```bash
   RAILS_ENV=test bundle exec rails db:prepare
   TEST_ENV_NUMBER=2 RAILS_ENV=test bundle exec rails db:prepare
   ```

3. Set `jobs: 2` in `.rbymtnts.yml`.

### Sharing the Bootsnap Cache (`BOOTSNAP_CACHE_DIR`)

Because `tmp` is excluded from temporary workspaces, apps using [Bootsnap](https://github.com/rails/bootsnap) rebuild its cache in every worker's baseline on every run. To reuse the cache across workers and runs, set both variables to **absolute** paths when launching `rbymtnts`:

```bash
BOOTSNAP_APP_ROOT="$PWD" BOOTSNAP_CACHE_DIR="$PWD/tmp/rbymtnts-bootsnap" bundle exec rbymtnts
```

Notes:

- **Do not omit `BOOTSNAP_APP_ROOT`.** On Ruby 4.1+ with Bootsnap 1.27+, app files are otherwise cached by path relative to each workspace, so parallel workers can load each other's mutations and report wrong results without any error.
- Do not move these assignments into `test_command` as is: `$PWD` there is the temporary workspace, so nothing is shared.
- This works only when the app loads `bootsnap/setup` (the Rails default in `config/boot.rb`). Apps that call `Bootsnap.setup(cache_dir: ...)` directly ignore `BOOTSNAP_CACHE_DIR`.
- Do not use this with `Bootsnap.enable_frozen_string_literal(app_only: true)` on Bootsnap 1.27+: it uses `BOOTSNAP_APP_ROOT` to find app files, so it would skip the files in the workspaces.
- The cache keeps growing: app files are cached by absolute path, and workspace paths change on every run. Delete the directory from time to time while `rbymtnts` is not running.

### Local Bundler Settings (`BUNDLE_WITHOUT`)

Settings in the project's `.bundle/config` do not reach `test_command`: `.bundle` is excluded from temporary workspaces, and `Bundler.with_unbundled_env` strips outer `BUNDLE_*` variables. For example, with `bundle config set --local without production`, the baseline fails with `Bundler::GemNotFound` for the gems you did not install.

Set the required variables (such as `BUNDLE_WITHOUT` or `BUNDLE_FROZEN=true`) inside `test_command`:

```yaml
test_command: BUNDLE_WITHOUT=production bundle exec rspec
```

`BUNDLE_DEPLOYMENT=true` makes Bundler look for gems in `vendor/bundle`, so it also needs `BUNDLE_PATH` as described in the next section.

### Projects Using Local `vendor/bundle` (`.bundle/config`)

Because `.bundle` and `vendor/bundle` are excluded from temporary workspaces and `test_command` runs under `Bundler.with_unbundled_env` (which strips outer `BUNDLE_*` variables), projects using `bundle config set --local path vendor/bundle` (including `ruby/setup-ruby` with `bundler-cache: true`) fail on the baseline pass with `Bundler::GemNotFound`.

Pass an **absolute** `BUNDLE_PATH` inside `test_command` (evaluated after `Bundler.with_unbundled_env`):

- **CLI override:**

  ```bash
  bundle exec rbymtnts --test-command "BUNDLE_PATH=\"$PWD/vendor/bundle\" bundle exec rspec"
  ```

- **`.rbymtnts.yml` via a non-`BUNDLE_*` variable:**

  ```yaml
  test_command: BUNDLE_PATH="${APP_ROOT:?Set APP_ROOT to the project root}/vendor/bundle" bundle exec rspec
  ```

  ```bash
  APP_ROOT="$PWD" bundle exec rbymtnts
  ```

Notes:

- Pass any other required [local Bundler settings](#local-bundler-settings-bundle_without) alongside `BUNDLE_PATH` in `test_command`.
- **Do not set `BUNDLE_APP_CONFIG`** to the original `.bundle` directory: local `.bundle/config` overrides `ENV["BUNDLE_PATH"]` with a relative `"vendor/bundle"` path (which fails in the temporary workspace) and exposes the original `.bundle/config` to writes.
- `BUNDLE_PATH` points directly to the original `vendor/bundle` (not a read-only copy). Normal test runs do not write there, but any test that modifies `vendor/bundle` (e.g. `bundle install` or gem-internal caches) affects the original tree and other parallel workers. Relative `path:` gems inside the project still load from each worker's mutated workspace.

### Tests Depending on `node_modules`

Because root-level `node_modules` is excluded from temporary workspaces, tests that read frontend assets from `node_modules` (e.g. Rails view or stylesheet specs) can fail on the baseline pass with missing-file errors (`ENOENT`).

Symlink the original `node_modules` idempotently inside `test_command` using an **absolute** path (each worker reuses its workspace across baseline and mutant runs):

- **CLI override:**

  ```bash
  bundle exec rbymtnts --test-command "if [ ! -L node_modules ]; then ln -s \"$PWD/node_modules\" node_modules; fi && bundle exec rspec"
  ```

- **`.rbymtnts.yml` via a non-`BUNDLE_*` variable:**

  ```yaml
  test_command: 'if [ ! -L node_modules ]; then ln -s "${APP_ROOT:?Set APP_ROOT to the project root}/node_modules" node_modules; fi && bundle exec rspec'
  ```

  ```bash
  APP_ROOT="$PWD" bundle exec rbymtnts
  ```

Notes:

- The symlink points directly to the original `node_modules` (not read-only), so writes under `node_modules` (e.g. `node_modules/.cache`) persist in the original tree and can interfere across parallel workers. Workspace cleanup removes only the symlink.
- In monorepos (Yarn/pnpm workspaces) or projects with locally linked packages, symlinks inside `node_modules` resolve relative to the original tree rather than the worker's mutated copy.

## ERB Templates

`.erb` files are targeted like `.rb` files: by default in `lib` and `app`, in directories given as paths, and in diff mode.

- The Ruby in `<% %>`, `<%= %>`, and `<%== %>` is mutated by the same [mutators](#mutators) as a `.rb` file, as if the template were the body of a method. `erb_output_removal` and `erb_block_body` are for templates only.
- HTML is never mutated on its own, but it goes with a block that is removed.
- `string_literal` and `string_interpolation` leave out the strings that `class` and `style` values are made of, because emptying them rarely reveals a missing test. No setting brings these mutations back.
  - These are the values of the HTML attributes `class` and `style`, and of `class`, `classes`, `style`, `*_class`, and `*_classes` keys in the arguments of any method and in hashes: `class="<%= "a" if b %>"`, `link_to(x, y, class: ["a", ("b" if c)])`, `render("x", icon_class: "a")`. The strings may be joined with `join`, `+`, `<<`, or `concat`, filtered with `compact` or `compact_blank`, or passed to `class_names` or `token_list`.
  - All other strings are emptied as usual, including those in `data-*` attributes and keys and under `data:`, those that a value only compares with or looks up, those in the arguments of other methods, those assigned to a variable first, and those in HTML attributes that are not clearly delimited or are inside a comment, a `<script>` (including `javascript_tag`), or a template of a format other than `html` and `turbo_stream`, such as `.js.erb`.
  - The other mutators work on `class` and `style` values too: `conditional` changes the `if` in `class="<%= "a" if b %>"`, and `erb_output_removal` empties the tag.
- Templates are parsed the way Rails does it, so lines that start with `%` are text, not Ruby.
- Templates are read as UTF-8, whatever an `encoding` comment says.
- [Comments](#ignoring-mutations-with-comments) can ignore mutations here too.

A template that cannot be parsed stops the run with exit code `2`, as a `.rb` file does. Use `exclude` for templates that no test renders, such as those of generators:

```yaml
exclude:
  - lib/generators/**/templates/**
```

## Ignoring Mutations with Comments

Use `# rbymtnts:` directives in source files. All three forms accept optional mutator names and an optional `-- <reason>` suffix:

1. **End-of-line** (that line only):

   ```ruby
   value = flag ? a : b # rbymtnts:disable conditional -- equivalent fallback
   ```

2. **Next line** (standalone comment; applies to the next line):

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

- Omit mutator names to match **all** mutators (`# rbymtnts:disable -- equivalent`). Separate multiple names with commas and/or spaces.
- Reasons start with `--` surrounded by whitespace (or at end of line); `--reason` without a space is rejected.
- `disable-next-line` and `enable` must be on their own comment lines. Misplaced, malformed, or unknown-mutator directives fail with exit code `2`.
- End-of-line `# rbymtnts:disable` on a heredoc opening line, or `# rbymtnts:disable-next-line` directly above it, covers mutations inside that heredoc's body (`heredoc`, `string_interpolation`, `rails_ar_order`, and `#{...}` expressions, including backtick and multi-opener heredocs). Precedence: inline/next-line directive on the mutation's own lines > innermost matching heredoc opener directive > enclosing block directive (for `method_body`, `def`-line and whole-body directives take precedence).
- Multiline `regexp` mutations inside the pattern cannot use inline Ruby comments (where `#` is pattern syntax or a regex comment); use a block directive around the literal or an [`ignore`](#ignore-rules-ignore) rule. Flag mutations sit on the closing line and accept end-of-line directives.
- For `method_body`, place a directive on or directly above the `def` line, or cover every non-blank, non-comment body line with a block directive.

In ERB templates, write the same directives in `<%# %>`, or in a Ruby comment that is followed by another line of the same tag:

```erb
<%= admin ? "Edit" : "View" %> <%# rbymtnts:disable conditional -- checked elsewhere %>

<%# rbymtnts:disable-next-line erb_output_removal -- decoration only %>
<%= icon("star") %>

<%# rbymtnts:disable erb_block_body, erb_output_removal %>
<% items.each do |item| %>
  <li><%= item %></li>
<% end %>
<%# rbymtnts:enable erb_block_body, erb_output_removal %>

<%= render "card",
  compact: true, # rbymtnts:disable boolean -- looks the same
  title: title %>
```

- A directive is on its own line if the line has nothing but blanks and that `<%# %>` or Ruby comment. A `disable` next to HTML or another tag, or right after the `<%` of its own tag, is for that line only.
- A `<%# %>` with a directive must be on a single line. A directive in a Ruby comment on the last line of a tag (`<%= foo # rbymtnts:disable %>`) fails with exit code `2`, because the comment can also hide what follows the tag.
- Put the directive on the line above where a comment is a syntax error in Rails: on the line of `<% case x %>`, since Rails then keeps the line break before the first `<% when %>`, and after a `do |x|` or `{ |x|` that ends a `<%= %>`.

## Mutators

42 default mutators are enabled out of the box; 10 opt-in mutators can be enabled via `enabled_mutators`.

Common rules across mutators:

- **Syntax & deduplication**: Mutations producing invalid Ruby syntax (per Prism) or identical mutated bytes to another mutation in the same file are skipped automatically. Unselected opt-in mutators are never generated or counted in `ignored`.
- **Safety guards**: Removal and swap mutators skip mutations that contain or cross a heredoc body, drop/reorder the first definition of an enclosing-scope local variable read afterward before reassignment, or drop the only reads of an enclosing block's implicit parameter (`_1`..`_9`, `it`). The ERB mutators may remove a heredoc body or the only reads of a block's implicit parameter.
- **Line layout**: Removal and replacement mutators preserve line breaks and comments wherever possible so following line numbers stay aligned.
- **Method-name swaps** (`method_call`, `alias_swap`, `find_detect_swap`, `cardinality_swap`, `rails_persistence`): Replace only the method name on call expressions (preserving arguments, blocks, `&.`, and `{ key: }` shorthand), prepend `self.` to unparenthesized receiverless calls when the replacement name collides with a local variable/parameter in scope, and skip non-calls (locals, setters, symbols).
- **Declaration removals** (`mixin_removal`, `declaration_removal`, `attr_accessor`, `visibility_removal`, and Rails declaration mutators): Target independent receiverless calls written directly inside a matching class/module body (including implicit `begin`/`rescue`/`else`/`ensure`) or supported concern block. Expression sub-parts (`x = ...`, `... if cond`), explicit receivers, and calls inside methods, other blocks, or at top level are excluded.

### Default Mutators

| Identifier | Transformations | Notes |
| --- | --- | --- |
| `boolean` | `true` ↔ `false` | |
| `conditional` | `if` / `elsif` / `unless` / `? :` condition → `true`, `false` | Skips conditions that are already `true`/`false` or contain heredocs. |
| `case_branch` | Remove each `when` clause (2+ clauses) or each `when` condition (2+ conditions); sole `when` body → `nil` | Covers `case x` / `case`, splat conditions, and nested `case`. Never removes `else`. Skips `case`/`in` pattern matching and trailing literal-condition `nil`-body `when` clauses when `else` also yields `nil`. |
| `rescue_body` | `rescue` clause body or `rescue` modifier expression → `nil` | Covers explicit `begin`, implicit `def`/block/lambda/class/module `rescue`, and `rescue` modifiers. Skips empty or `nil`/`()`-only bodies, direct `return [nil]`/`next [nil]` bodies (handled by `rescue_clause_removal`), and bodies containing `=begin`. |
| `rescue_exception_removal` | Remove each exception expression in a `rescue` with 2+ exceptions (e.g. `rescue A, B` → `rescue B` / `rescue A`) | Covers explicit/implicit `rescue` clauses including splats and multi-line lists. Excludes bare/single-exception `rescue` and `rescue` modifiers. |
| `rescue_clause_removal` | Remove each `rescue` clause skipped by `rescue_body` (empty, `nil`/`()`-only, or direct `return [nil]`/`next [nil]`) | Complements `rescue_body` without duplicating it. Excludes `rescue` modifiers, empty `begin` bodies, the sole `rescue` when `else` is present, and clauses containing `=begin`. |
| `logical` | `&&` ↔ `\|\|`, `and` ↔ `or`, `!x` / `not x` → `x` | Preserves `not(x)` parentheses; skips explicit dot-call `x.!`. |
| `logical_side_removal` | `a && b` → `a`, `b`; `a \|\| b` → `a`, `b`; `a and b` → `a`, `b`; `a or b` → `a`, `b` | Parenthesizes the kept operand when needed and skips void control-flow expressions in conditions. Excludes `&&=`/`\|\|=` and left-operand removals writing any local read outside it. |
| `comparison` | `==` ↔ `!=`, `<` → `<=` / `>`, `<=` → `<`, `>` → `>=` / `<`, `>=` → `>` | Binary single-argument calls only (non-splat). |
| `arithmetic` | `+` ↔ `-`, `*` ↔ `/` | Binary single-argument calls only; excludes unary `+@`/`-@` and compound assignments (`+=`, etc.). |
| `range_boundary` | `a..b` ↔ `a...b`, `..b` ↔ `...b` | Covers bounded and beginless ranges (including in patterns). Excludes endless ranges (`a..`, `a...`). |
| `method_body` | Non-empty `def` body → `nil` | Supports normal and endless `def` and implicit `begin`/`rescue`/`else`/`ensure`. Skips empty and `nil`-only bodies (`nil`, `return`, `return nil`, `()`). |
| `block_body` | Non-empty block or lambda body inside `def` → `nil` | Covers `do...end`, `{...}`, and `->` inside `def` bodies and parameter defaults. Skips blocks outside `def`, empty/`nil`-only bodies (`nil`, `()`, `next [nil]`, lambda `return [nil]`), and blocks using `_1`..`_9` or `it`. |
| `default_argument` | Remove default value of optional positional/keyword parameter in `def` (making it required) | Covers first/last optional positional parameters (excluding the last when `*`/`...` follows) and all optional keyword parameters in `def`. Excludes blocks/lambdas and middle optional positional parameters. |
| `method_call` | `select` / `filter` → `reject`, `reject` → `select`, `map` → `each`, `any?` ↔ `all?`, `first` ↔ `last`, `blank?` ↔ `present?` | Follows common method-name swap rules. |
| `time_direction` | `.ago` ↔ `.from_now`, `.beginning_of_{day,week,month,year}` ↔ `.end_of_{day,week,month,year}` | Requires an explicit receiver (including `self.` and `&.`) and no arguments or block. Excludes duration units (`.days`, etc.). |
| `safe_navigation` | `&.` → `.` | Covers safe-navigation calls (`a&.b`) and compound writes (`a&.b \|\|= c`, `a&.b += c`). |
| `numeric_literal` | Non-zero integer / float literal → `0` | Covers unsigned and signed (`+`/`-`) integers and floats, parenthesizing when needed for precedence (`-+1.abs` → `-(0).abs`). Excludes zero literals, rationals (`1r`), imaginaries (`1i`), and `__LINE__`. |
| `numeric_boundary` | Integer literal `n` → `n - 1`, `n + 1` | Covers all integer literals (including `0`, signed, underscored, and non-decimal radices), parenthesizing when needed for precedence (`0**2` → `(-1)**2`). Excludes floats, rationals, imaginaries, and `__LINE__`. |
| `string_literal` | Non-empty plain string literal → `""` | Covers quoted and `%q`/`%Q`/`%` plain strings (including inside `#{...}`). Excludes empty strings, interpolated strings, heredocs, `%w`/`%W`, `?a`, symbols, regexps, backticks/`%x`, `__FILE__`, and the strings of `class` and `style` values in [ERB templates](#erb-templates). |
| `string_interpolation` | Each interpolation → `#{}`, one at a time; whole interpolated string → `"#{}"` | Covers `#{...}`, `#@ivar`, `#@@cvar`, `#$gvar` in quoted/`%Q`/`%` strings (keeping unfrozen string semantics under `frozen_string_literal: true`). In heredocs, only empties interpolations (body emptying is `heredoc`). Excludes plain strings, empty `#{}`, `%W`, dynamic symbols, regexps, backticks/`%x`, and the strings of `class` and `style` values in [ERB templates](#erb-templates). |
| `heredoc` | Non-empty heredoc body → empty (keeping opener and terminator) | Covers `<<`, `<<-`, `<<~` (quoted or unquoted, with or without interpolation, multi-opener lines, nested heredocs). Under `frozen_string_literal: true`, an emptied heredoc becomes frozen. Excludes empty bodies and backtick heredocs. |
| `regexp` | Remove each anchor (`\A`, `\z`, `\Z`, `^`, `$`); `+` ↔ `*`; remove optional `?`; toggle `i` flag | Covers static `/.../` and `%r` literals (including `x` mode); preserves lazy/possessive markers on `+`/`*` and removes them with `?`. Toggles `i` only when it can affect case matching outside inline `(?i)`/`(?-i)`. Excludes interpolated regexps, `Regexp.new`, escapes, character classes, group syntax, intervals, and mutations Ruby rejects or warns on. |
| `array_element_removal` | Remove each element of an array literal with 2+ elements | Covers `[...]` and `%w`/`%W`/`%i`/`%I` (including splats and trailing implicit hashes). Single-element arrays are left to `collection_empty`. Excludes unbracketed arrays (`a = 1, 2`) and array/word-array patterns. |
| `hash_element_removal` | Remove each pair or double splat of a `{...}` hash with 2+ elements | Single-pair hashes are left to `collection_empty`. Excludes braceless keyword/hash arguments and hash patterns. |
| `collection_empty` | Non-empty array or hash literal → empty literal with same delimiters (`[]`, `%w[]`, `{}`) | Covers the literals targeted by `array_element_removal` and `hash_element_removal`, including single-element ones. Excludes unbracketed arrays, braceless hashes, and pattern-matching literals. |
| `superclass_removal` | `class Foo < Bar` → `class Foo` | Removes `< ...` on `class` definitions (including `Object` and expressions). Skips `Class.new(...)` and superclasses containing heredocs. |
| `mixin_removal` | Remove `include` / `extend` / `prepend` declaration | Targets class/module bodies and [concern blocks](#activesupportconcern-blocks). Excludes zero-arg calls and calls with blocks. |
| `declaration_removal` | Remove `alias_method` / `delegate` declaration | Targets class/module bodies and [concern blocks](#activesupportconcern-blocks). Excludes the `alias` keyword, zero-arg calls, and calls with blocks. |
| `attr_accessor` | Remove `attr_reader` / `attr_writer` / `attr_accessor`; also `attr_accessor` → `attr_reader`, `attr_writer` | Targets class/module bodies and [concern blocks](#activesupportconcern-blocks). Excludes legacy `attr`, zero-arg calls, and calls with blocks. |
| `statement_removal` | Remove a standalone call, attribute/index write, or `<<` inside `def` whose value is discarded | Targets non-last statements, tail statements in `ensure`/`while`/`until`/`for` or `begin` with `else`, and branch tails in non-tail control flow. Excludes return-value candidates, sub-expressions, `defined?`, local/ivar/cvar/gvar/const/multi assignments, control flow (`return`/`break`/`next`/`super`/`yield`), and calls outside `def`. |
| `erb_output_removal` | `<%= x %>` / `<%== x %>` in an ERB template → `<%=  %>` / `<%==  %>` | Removes the whole expression, including a trailing `if`, a block up to its `end` in another tag, and heredoc bodies. Skips tags holding several statements (left to `statement_removal`), a block whose last tag ends with a Ruby comment or has more code after its `end`, assignments of a local variable read later in the same block or template, and outputs whose removal would change the arity of an enclosing lambda or the value of `_1`. |
| `erb_block_body` | Remove everything between the opening and closing tags of a block or lambda in an ERB template (e.g. `<% xs.each do \|x\| %>...<% end %>` → `<% xs.each do \|x\| %><% end %>`) | Covers `do...end`, `{...}`, and `->` that start and end in different tags; those within one tag are left to `block_body`. Skips blocks holding only blanks and ERB comments, blocks whose opening or closing tag ends with a Ruby comment, and the same local variables and implicit parameters as `erb_output_removal`. |
| `rails_validation_removal` | Remove validation declaration in a Rails model or ActiveModel class (or remove only `validate` in `validate def foo; end`) | Targets `validates`, `validates!`, `validate`, `validates_with`, `validates_each`, `validates_associated`, and standard Rails 8.1 `validates_*_of` helpers in [Rails models](#rails-models-controllers-and-concerns) and concern `included` blocks, and the same except `validates_associated` and `validates_uniqueness_of` in [ActiveModel classes](#rails-models-controllers-and-concerns). Requires a positional argument (or block for `validate`). Excludes custom/gem helpers, options-only calls, and calls with `def` or class-body local assignments in their arguments. |
| `rails_validation_option` | Remove `if:` / `unless:` / `on:` (and uniqueness `scope:`); `on: :create` ↔ `on: :update` | Targets the same validation declarations as `rails_validation_removal` (top-level options and `{...}` validator sub-hashes on `validates`/`validates!`). Excludes `nil`-valued, string/dynamic-key, and boolean/numeric options (covered by `boolean`/`numeric_boundary`), and options containing `def`. |
| `rails_callback_removal` | Remove callback declaration in a Rails controller, model, or ActiveModel class (or remove only the macro in `before_save def foo; end`) | Targets controller `before_`/`after_`/`around_action` (with `prepend_`/`append_`/`skip_`) in [Rails controllers](#rails-models-controllers-and-concerns), standard model lifecycle/commit callbacks in [Rails models](#rails-models-controllers-and-concerns), both in concern `included` blocks, and `before_validation`/`after_validation` in [ActiveModel classes](#rails-models-controllers-and-concerns). Requires a positional arg or block (`skip_*_action` requires a positional arg). Excludes `set_callback`, `skip_callback`, custom `define_model_callbacks`, `before_filter`, and calls with `def` or class-body local assignments in arguments. |
| `rails_callback_option` | Remove `only:` / `except:` / `if:` / `unless:` (controller) or `if:` / `unless:` / `on:` (model and ActiveModel class); `only:` ↔ `except:`; `on: :create` ↔ `on: :update` | Targets the same declarations as `rails_callback_removal`. Expands shorthand `only:` → `except: only` (skips swap when both keys exist). Excludes `nil`-valued options, mismatched controller/model keys, string/dynamic keys, and options containing `def`. |
| `rails_scope_removal` | Remove `scope` or `default_scope` declaration in a Rails model | Targets 2-arg `scope` (name + body, with optional extension block) and `default_scope` (block or 1 body arg) in [Rails models](#rails-models-controllers-and-concerns) and concern `included` blocks. Excludes `def self.*`, splats, invalid arities, and calls with `def` or class-body local assignments in arguments (methods in extension blocks are allowed). |
| `rails_normalizes_removal` | Remove `normalizes` declaration in a Rails model or ActiveModel class | Targets `normalizes` with at least one non-`Hash` attribute arg and a trailing `with:` (or `**`) option in [Rails models and ActiveModel classes](#rails-models-controllers-and-concerns) and concern `included` blocks. Excludes calls with `def` or class-body local assignments in arguments. |
| `rails_ar_order` | `:asc` ↔ `:desc`, `"asc"` ↔ `"desc"` (case-preserving), and SQL `ASC` ↔ `DESC` in `order` / `reorder` | Applies anywhere without blocks; inspects hash/keyword values (including nested table hashes) and string/heredoc SQL fragments passed directly or to `Arel.sql(...)` (ignoring SQL comments, quotes, and non-direction tokens). Excludes column-only `order(:id)` and Arel method chains (`.desc`). |
| `rails_ar_query` | `where.not(...)` → `where(...)`; remove chained `.distinct` / `.distinct(v)` / `.unscoped` / `.limit(n)` / `.offset(n)` | Applies anywhere to `.` and `&.` call chains without blocks (`.not` requires an arg-less, block-less `where` receiver; `.unscoped` takes 0 args; `.distinct` 0–1 positional; `.limit`/`.offset` 1 positional). Excludes receiverless calls and keyword/splat/extra args. |
| `rails_http_status` | Replace Rack/Rails HTTP status symbol on `head` or `status:` with an alternative (`:ok` → `:no_content`, other non-3xx → `:ok`; 3xx → `:found`, `:found` → `:see_other`) | Targets receiverless/`self.` `head`, `render`, `redirect_to`, `redirect_back`, `redirect_back_or_to`, `send_data`, and `send_file` inside instance methods of [Rails controllers](#rails-models-controllers-and-concerns) and concerns under `app/controllers/` (body or `included`). Excludes integers (`numeric_literal`/`numeric_boundary`), strings, unknown symbols, and class/singleton methods. |

### Optional Mutators (`enabled_mutators`)

| Identifier | Transformations | Notes |
| --- | --- | --- |
| `alias_swap` | `map` ↔ `collect`, `select` ↔ `filter` | Follows common method-name swap rules; does not speculate receiver equivalence. |
| `find_detect_swap` | `find` ↔ `detect` | Opt-in because `Enumerable#find` and `#detect` are aliases while receivers like `ActiveRecord::FinderMethods#find` differ. |
| `cardinality_swap` | `count` ↔ `size` ↔ `length` (all 6 directions) | Follows common method-name swap rules; excludes compound assignments (`a.count += 1`). |
| `visibility_removal` | Remove `private` / `protected` / `public` / `private_class_method` / `public_class_method` declaration, one static method name at a time, or modifier only (`private def a` → `def a`) | Targets class/module bodies and [concern blocks](#activesupportconcern-blocks). Multi-line removals change only the removed name's line (substituting a neighbour name when removing a separator would cross lines). Excludes `module_function`, `*_constant`, bare `*_class_method`, empty arrays, dynamic names, multiple/mixed `def` args, and keyword/block args. |
| `rails_persistence` | `save!` → `save`, `create!` → `create`, `update!` → `update`, `destroy!` → `destroy`, `find_or_create_by!` → `find_or_create_by`, `create_or_find_by!` → `create_or_find_by`, `first_or_create!` → `first_or_create` | Applies to every matching call anywhere (not restricted to Rails models); follows common method-name swap rules. Excludes other bang methods (`find_by!`, `reset!`, `insert!`, `upsert!`) and non-bang calls. |
| `argument_removal` | Remove each positional or keyword argument of a call, explicit `super(...)`, or `yield`, one at a time | Keeps `foo()` / `super()` when removing the sole argument, and parenthesizes unparenthesized calls when needed to preserve parsing. Excludes splats (`*a`, `**h`), `&b`, `...`, operators, setters, index access (`a[i]`), and implicit `super`. |
| `argument_swap` | Swap each pair of positional arguments of a call, explicit `super(...)`, or `yield` | Covers the same calls as `argument_removal` (skips identical-text pairs and keyword args; parenthesizes unparenthesized calls when swapping the first arg). Also skips swaps that would reorder a local definition relative to a bare call, `it`, or read of that variable, and swaps of two literal names (symbols or strings without interpolation) in receiverless `attr` / `attr_reader` / `attr_writer` / `attr_accessor`, `private` / `public` / `protected` / `module_function`, `private_class_method` / `public_class_method`, `private_constant` / `public_constant`, and `delegate` with a literal `to:` key, where the order declares the same things. These calls are recognized by name and form only, even if their return value is used. |
| `symbol_literal` | Replace value-position symbol with `:__rbymtnts__`, preserving delimiters (e.g. `:"to do"` → `:"__rbymtnts__"`, `%i[a b]` → `%i[__rbymtnts__ b]`) | Covers return values, comparisons, assignments, hash/keyword values, `%i`/`%I`, and ordinary arguments. Excludes hash/keyword keys, `&:name`, `alias`/`undef`, interpolated symbols, `:__rbymtnts__`, and name-position arguments of reflection/metaprogramming/declaration calls (e.g. `send`, `define_method`, `attr_*`, `private`, `delegate`, `Struct.new`, `Data.define`, `reduce`, and Rails model/controller/ActiveModel DSL macros—see [lib/rbymtnts/mutators/symbol_literal.rb](lib/rbymtnts/mutators/symbol_literal.rb) for the full list). |
| `rails_association_dependent` | Remove `dependent:` symbol on `has_many` / `has_one` / `belongs_to`, and swap with valid macro-specific alternatives | Targets [Rails models](#rails-models-controllers-and-concerns) and concern `included` blocks (1–2 non-`Hash` positional args). Handles `:destroy`, `:delete_all` (`:delete` on `has_one`), `:nullify`, `:restrict_with_exception`, `:restrict_with_error`, and `:destroy_async` on `has_many`/`has_one`, and `:destroy`, `:delete`, `:destroy_async` on `belongs_to` (skipping `:destroy_async` when `ensuring_owner_was:` is present). Excludes `has_and_belongs_to_many` and non-symbol/invalid values. |
| `method_chain_removal` | Remove chained zero-arg `.compact`, `.uniq`, `.flatten`, `.reverse`, `.sort`, `.strip`, `.lstrip`, `.rstrip`, `.chomp`, `.chop`, `.downcase`, `.upcase`, `.capitalize`, `.swapcase`, `.compact_blank`, `.squish`, `.presence` | Applies to `.` and `&.` calls with an explicit receiver and no arguments or block. Excludes `.squish` directly on a heredoc receiver. |

### Rails Models, Controllers, and Concerns

Rails-aware mutators (`rails_validation_removal`, `rails_validation_option`, `rails_callback_removal`, `rails_callback_option`, `rails_scope_removal`, `rails_normalizes_removal`, `rails_http_status`, `symbol_literal`, and `rails_association_dependent`) classify each `class` solely from the superclass constant path written in its own `class` definition, the `include` calls written directly in its body (constant paths with or without leading `::`), and its file path—without loading the app, reading other files, or resolving enclosing namespaces or constant aliases. Nested classes and modules are judged on their own. (`rails_ar_order`, `rails_ar_query`, and `rails_persistence` match method calls anywhere without class context.)

- **Rails models**: Direct subclasses of `ApplicationRecord` or `ActiveRecord::Base` (not custom or indirect base classes like `Admin < User`).
- **Rails controllers**: Direct subclasses of `ApplicationController`, `ActionController::Base`, `ActionController::API`, or any constant path in `rails_controller_superclasses` (matched literally against the path written after `<` in any file path), plus classes under `app/controllers/` whose direct superclass path ends in `Controller` (e.g. `Api::BaseController`).
- **ActiveModel classes**: Classes with a receiverless `include` of these modules directly in their body. Only the declarations the module provides are targeted:
  - Validations: `ActiveModel::Validations`, `ActiveModel::API`, or `ActiveModel::Model`.
  - `before_validation` / `after_validation`: `ActiveModel::Validations::Callbacks` or `ActiveModel::Attributes::Normalization` (`ActiveModel::Model` alone does not provide them).
  - `normalizes`: `ActiveModel::Attributes::Normalization`.
  - `attribute`: `ActiveModel::Attributes` (only `symbol_literal` uses it, to leave the attribute name alone).

### `ActiveSupport::Concern` Blocks

`mixin_removal`, `declaration_removal`, `attr_accessor`, and `visibility_removal` mutate declarations directly inside a concern's `included` and `class_methods` blocks. Rails declaration mutators (`rails_validation_*`, `rails_callback_*`, `rails_scope_removal`, `rails_normalizes_removal`, `rails_association_dependent`) mutate directly inside `included` blocks only (without looking up including classes; `rails_callback_*` targets both controller and model callbacks there). `rails_http_status` mutates instance methods directly in a concern under `app/controllers/` or inside its `included` blocks.

```ruby
module Trackable
  extend ActiveSupport::Concern

  included do
    include Auditable               # mixin_removal: removed
    attr_accessor :tag              # attr_accessor: removed, or -> attr_reader / attr_writer
    validates :tag, presence: true  # rails_validation_removal: removed
    after_save :touch_owner         # rails_callback_removal: removed
    scope :tagged, -> { where.not(tag: nil) } # rails_scope_removal: removed
  end

  class_methods do
    def build; new; end
    private :build                  # visibility_removal (when enabled): removed
  end
end
```

A module is treated as a concern only when its own body calls `extend ActiveSupport::Concern` (or `::ActiveSupport::Concern`) before the receiverless, argument-less `included` or `class_methods` block. Other hooks (`prepended`), `included(base)`, nested blocks (`with_options`), and classes are not treated as concern blocks.

Inside those blocks, `def foo` in `included` resolves `method_scope` to `Mod#foo` and `def bar` in `class_methods` resolves to `Mod.bar` (for `ignore: method:` and JSON output); singleton methods, relative nested classes/modules, and methods in nested dynamic blocks remain `nil`.

## Development

Requires Ruby `>= 3.3.0` and [mise](https://mise.jdx.dev/). The development Ruby version is pinned in `.tool-versions`.

```bash
mise install               # install Ruby, hk, and Git hooks
bin/setup                  # install gems and RBS signatures of dependencies
bundle exec rake           # run Minitest, Standard, and Steep
bundle exec exe/rbymtnts   # run mutation tests against rbymtnts itself (uses .rbymtnts.yml)
```

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
