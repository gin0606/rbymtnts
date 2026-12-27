# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "open3"
require "tmpdir"

class TestGitDiff < Minitest::Test
  include GitTestHelper

  def test_parse_diff_single_line_addition_and_modification
    diff = <<~DIFF
      diff --git a/lib/add.rb b/lib/add.rb
      index 1111111..2222222 100644
      --- a/lib/add.rb
      +++ b/lib/add.rb
      @@ -1,0 +2 @@
      +true
      diff --git a/lib/mod.rb b/lib/mod.rb
      index 1111111..2222222 100644
      --- a/lib/mod.rb
      +++ b/lib/mod.rb
      @@ -5 +5 @@ def check
      -false
      +true
    DIFF

    parsed = Rbymtnts::GitDiff.parse_diff(diff)
    assert_equal({"lib/add.rb" => [2..2], "lib/mod.rb" => [5..5]}, parsed)
  end

  def test_parse_diff_multi_line_and_multiple_hunks
    diff = <<~DIFF
      diff --git a/lib/calc.rb b/lib/calc.rb
      index 1111111..2222222 100644
      --- a/lib/calc.rb
      +++ b/lib/calc.rb
      @@ -2,2 +2,4 @@ class Calc
      -  a = 1
      -  b = 2
      +  a = 10
      +  b = 20
      +  c = 30
      +  d = 40
      @@ -10,0 +12,2 @@ class Calc
      +  e = true
      +  f = false
    DIFF

    parsed = Rbymtnts::GitDiff.parse_diff(diff)
    assert_equal({"lib/calc.rb" => [2..5, 12..13]}, parsed)
  end

  def test_parse_diff_ignores_delete_only_hunks_deleted_files_and_unchanged_renames
    diff = <<~DIFF
      diff --git a/lib/delete_only.rb b/lib/delete_only.rb
      index 1111111..2222222 100644
      --- a/lib/delete_only.rb
      +++ b/lib/delete_only.rb
      @@ -5,3 +4,0 @@
      -a = 1
      -b = 2
      -c = 3
      diff --git a/lib/mixed.rb b/lib/mixed.rb
      index 1111111..2222222 100644
      --- a/lib/mixed.rb
      +++ b/lib/mixed.rb
      @@ -2,2 +1,0 @@
      -old1
      -old2
      @@ -8 +6,2 @@
      -old3
      +new3
      +new4
      diff --git a/lib/removed.rb b/lib/removed.rb
      deleted file mode 100644
      index 1111111..0000000
      --- a/lib/removed.rb
      +++ /dev/null
      @@ -1,2 +0,0 @@
      -true
      -false
      diff --git a/lib/old_name.rb b/lib/new_name.rb
      similarity index 100%
      rename from lib/old_name.rb
      rename to lib/new_name.rb
      diff --git a/lib/renamed_and_edited.rb b/lib/renamed_target.rb
      similarity index 80%
      rename from lib/renamed_and_edited.rb
      rename to lib/renamed_target.rb
      --- a/lib/renamed_and_edited.rb
      +++ b/lib/renamed_target.rb
      @@ -3 +3 @@
      -true
      +false
    DIFF

    parsed = Rbymtnts::GitDiff.parse_diff(diff)
    assert_equal(
      {
        "lib/mixed.rb" => [6..7],
        "lib/renamed_target.rb" => [3..3]
      },
      parsed
    )
  end

  def test_parse_diff_handles_special_and_quoted_paths
    diff = [
      "diff --git a/lib/my file.rb b/lib/my file.rb",
      "--- a/lib/my file.rb\t",
      "+++ b/lib/my file.rb\t",
      "@@ -1 +1 @@",
      "-true",
      "+false",
      'diff --git "a/lib/q\"uote\\\\path.rb" "b/lib/q\"uote\\\\path.rb"',
      '--- "a/lib/q\"uote\\\\path.rb"',
      '+++ "b/lib/q\"uote\\\\path.rb"',
      "@@ -3,0 +4,2 @@",
      "+x = 1",
      "+y = 2",
      'diff --git "a/lib/\346\227\245\346\234\254\350\252\2360.rb" "b/lib/\346\227\245\346\234\254\350\252\2360.rb"',
      '--- "a/lib/\346\227\245\346\234\254\350\252\2360.rb"',
      '+++ "b/lib/\346\227\245\346\234\254\350\252\2360.rb"',
      "@@ -2 +2 @@",
      "-1",
      "+2",
      'diff --git "a/lib/tab\there.rb" "b/lib/tab\there.rb"',
      '--- "a/lib/tab\there.rb"\t2026-01-01',
      '+++ "b/lib/tab\there.rb"\t2026-01-01',
      "@@ -7 +7 @@",
      "-a",
      "+b",
      'diff --git "a/lib/unclosed.rb" "b/lib/unclosed.rb"',
      '+++ "b/lib/unclosed.rb',
      "@@ -1 +1 @@",
      "+ignored",
      'diff --git "a/lib/trailing_bs.rb" "b/lib/trailing_bs.rb"',
      '+++ "b/lib/trailing_bs.rb\\',
      "@@ -1 +1 @@",
      "+ignored",
      'diff --git "a/lib/short_octal.rb" "b/lib/short_octal.rb"',
      '+++ "b/lib/\7x\z.rb"',
      "@@ -2 +2 @@",
      "-1",
      "+2",
      "diff --git a/lib/plain.rb b/lib/plain.rb",
      "+++ lib/plain.rb",
      "@@ -4 +4 @@",
      "-1",
      "+2"
    ].join("\n") + "\n"

    parsed = Rbymtnts::GitDiff.parse_diff(diff)
    assert_equal(
      {
        "lib/my file.rb" => [1..1],
        'lib/q"uote\path.rb' => [4..5],
        "lib/日本語0.rb" => [2..2],
        "lib/tab\there.rb" => [7..7],
        "lib/\az.rb".sub("\az", "\axz") => [2..2],
        "lib/plain.rb" => [4..4]
      },
      parsed
    )

    assert_nil Rbymtnts::GitDiff.parse_plus_path("+++ ")
    assert_nil Rbymtnts::GitDiff.parse_plus_path('+++ ""')
    assert_nil Rbymtnts::GitDiff.parse_plus_path("+++ b/")
    assert_nil Rbymtnts::GitDiff.parse_plus_path("+++ /dev/null")
    assert_equal(
      "lib/\a\b\f\n\r\t\v\\\".rb",
      Rbymtnts::GitDiff.parse_plus_path('+++ "b/lib/\a\b\f\n\r\t\v\\\\\".rb"')
    )
    assert_equal "\\".b, Rbymtnts::GitDiff::SIMPLE_ESCAPES["\\".b]
    assert_equal "\"".b, Rbymtnts::GitDiff::SIMPLE_ESCAPES["\"".b]
    assert_equal "lib/日本語.rb", Rbymtnts::GitDiff.parse_plus_path("+++ b/lib/日本語.rb\t2026-01-01\r\n")
    assert_equal "\x82\xa0".b, Rbymtnts::GitDiff.decode_path("\x82\xa0".b)
  end

  def test_parse_diff_ignores_plus_header_lookalikes_inside_hunk_and_handles_binary_bytes_and_crlf
    diff = [
      "diff --git a/lib/tricky.rb b/lib/tricky.rb\r\n".b,
      "--- a/lib/tricky.rb\r\n".b,
      "+++ b/lib/tricky.rb\r\n".b,
      "@@ -1,1 +1,3 @@\r\n".b,
      "-old\n".b,
      "\\ No newline at end of file\n".b,
      "+first\n".b,
      "+++ b/lib/fake.rb\n".b,
      "+\x82\xa0\n".b,
      "\\ No newline at end of file\n".b,
      "@@ -10 +12 @@\n".b,
      "-true\n".b,
      "+false\n".b
    ].join

    parsed = Rbymtnts::GitDiff.parse_diff(diff)
    assert_equal({"lib/tricky.rb" => [1..3, 12..12]}, parsed)

    # Context lines (including blank context from diff.suppressBlankEmpty), delete-only hunk, and diff --git reset
    context_and_reset_diff = <<~DIFF
      diff --git a/lib/ctx.rb b/lib/ctx.rb
      +++ b/lib/ctx.rb
      @@ -1,3 +1,3 @@
       ctx_before
      -old_line
      +new_line
       ctx_after
      diff --git a/lib/inter_hunk.rb b/lib/inter_hunk.rb
      +++ b/lib/inter_hunk.rb
      @@ -2,4 +2,4 @@
      -a = 1
      +a = 2
       unchanged_line

      -b = 1
      +b = 2
      diff --git a/lib/no_plus.rb b/lib/no_plus.rb
      @@ -1 +1 @@
      +must_not_attach_to_ctx
      diff --git a/lib/zero_start.rb b/lib/zero_start.rb
      +++ b/lib/zero_start.rb
      @@ -1 +0,2 @@
      +invalid_zero_start
      +invalid_zero_start_2
      diff --git a/lib/after_del.rb b/lib/after_del.rb
      +++ b/lib/after_del.rb
      @@ -2 +2,0 @@
      +++ b/lib/next.rb
      @@ -1 +1 @@
      -a
      +b
    DIFF

    assert_equal(
      {
        "lib/ctx.rb" => [2..2],
        "lib/inter_hunk.rb" => [2..2, 5..5],
        "lib/next.rb" => [1..1]
      },
      Rbymtnts::GitDiff.parse_diff(context_and_reset_diff)
    )

    # CRLF blank context line (diff.suppressBlankEmpty on CRLF files)
    crlf_blank_ctx = "diff --git a/lib/crlf.rb b/lib/crlf.rb\r\n+++ b/lib/crlf.rb\r\n@@ -1,3 +1,3 @@\r\n+a\r\n\r\n+b\r\n"
    assert_equal({"lib/crlf.rb" => [1..1, 3..3]}, Rbymtnts::GitDiff.parse_diff(crlf_blank_ctx))

    # Truncated hunk followed by unexpected diff header flushes run and parses subsequent file
    truncated_hunk = <<~DIFF
      diff --git a/lib/trunc.rb b/lib/trunc.rb
      +++ b/lib/trunc.rb
      @@ -1,3 +1,3 @@
      +only_one_of_three
      diff --git a/lib/after_trunc.rb b/lib/after_trunc.rb
      +++ b/lib/after_trunc.rb
      @@ -2 +2 @@
      +recovered
    DIFF
    assert_equal(
      {"lib/trunc.rb" => [1..1], "lib/after_trunc.rb" => [2..2]},
      Rbymtnts::GitDiff.parse_diff(truncated_hunk)
    )

    # A hunk without new lines must not inherit the lines missing from a truncated hunk before it
    truncated_then_zero_start = <<~DIFF
      diff --git a/lib/trunc.rb b/lib/trunc.rb
      +++ b/lib/trunc.rb
      @@ -1,3 +1,3 @@
      +only_one_of_three
      @@ -1 +0,0 @@
      -old
      +++ b/lib/next.rb
      @@ -2 +2 @@
      +new
    DIFF
    assert_equal(
      {"lib/trunc.rb" => [1..1], "lib/next.rb" => [2..2]},
      Rbymtnts::GitDiff.parse_diff(truncated_then_zero_start)
    )

    # Truncated hunk at EOF must still flush its active run
    eof_truncated_hunk = <<~DIFF
      diff --git a/lib/eof_trunc.rb b/lib/eof_trunc.rb
      +++ b/lib/eof_trunc.rb
      @@ -1,3 +1,3 @@
      +only_one_of_three
    DIFF
    assert_equal({"lib/eof_trunc.rb" => [1..1]}, Rbymtnts::GitDiff.parse_diff(eof_truncated_hunk))

    # Hunks ending in '+' or ' ' must decrement new_remaining to 0 so a following +++ header is parsed, not swallowed
    adjacent_plus_headers = <<~DIFF
      +++ b/lib/after_add.rb
      @@ -1 +1 @@
      -old
      +new
      +++ b/lib/after_ctx.rb
      @@ -1,2 +1,2 @@
      +added
       ctx_tail
      +++ b/lib/third.rb
      @@ -3 +3 @@
      +final
    DIFF
    assert_equal(
      {"lib/after_add.rb" => [1..1], "lib/after_ctx.rb" => [1..1], "lib/third.rb" => [3..3]},
      Rbymtnts::GitDiff.parse_diff(adjacent_plus_headers)
    )
  end

  def test_parse_diff_handles_typechange_and_binary_file_boundary
    diff = <<~DIFF
      diff --git a/lib/a.rb b/lib/a.rb
      --- a/lib/a.rb
      +++ b/lib/a.rb
      @@ -1 +1 @@
      -true
      +false
      diff --git a/lib/img.bin b/lib/img.bin
      Binary files a/lib/img.bin and b/lib/img.bin differ
      diff --git a/lib/link.rb b/lib/link.rb
      deleted file mode 120000
      --- a/lib/link.rb
      +++ /dev/null
      @@ -1 +0,0 @@
      -target.rb
      diff --git a/lib/link.rb b/lib/link.rb
      new file mode 100644
      --- /dev/null
      +++ b/lib/link.rb
      @@ -0,0 +1,2 @@
      +def ok
      +  true
    DIFF

    parsed = Rbymtnts::GitDiff.parse_diff(diff)
    assert_equal({"lib/a.rb" => [1..1], "lib/link.rb" => [1..2]}, parsed)
  end

  def test_changes_matching_ranges_untracked_and_immutability
    changes = Rbymtnts::GitDiff::Changes.new(
      tracked: {
        +"lib/a.rb" => [3..5, 10..10],
        "lib/excl.rb" => [1...3, 1...1],
        "lib/日本語.rb" => [2..2],
        "lib/日本語.rb".b => [6..6],
        "lib/バイナリ.rb".b => [4..4],
        "lib/new.rb" => [1..2],
        "lib/empty.rb" => [],
        "lib/invalid.rb" => [0..0, 5..3, 1...1]
      },
      untracked: [+"lib/new.rb", +"lib/新規.rb", "lib/新規.rb".b]
    )

    refute_predicate changes, :empty?
    assert_predicate changes.tracked, :frozen?
    assert_predicate changes.untracked, :frozen?
    assert_predicate changes.ranges_for("lib/a.rb"), :frozen?
    assert changes.tracked.keys.all?(&:frozen?)
    assert changes.untracked.all?(&:frozen?)

    assert changes.include_file?("lib/a.rb")
    assert changes.include_file?("lib/excl.rb")
    assert changes.include_file?("lib/new.rb")
    refute changes.tracked.key?("lib/new.rb"), "tracked and untracked must stay disjoint"
    refute changes.include_file?("lib/empty.rb")
    refute changes.include_file?("lib/invalid.rb")
    refute changes.include_file?("lib/other.rb")

    # Cross-encoding lookup (both UTF-8 -> BINARY and BINARY -> UTF-8) and duplicate byte-key merging
    assert_equal 2, changes.untracked.size
    assert_equal [2..2, 6..6], changes.tracked["lib/日本語.rb"]
    assert changes.include_file?("lib/日本語.rb")
    assert changes.include_file?("lib/日本語.rb".b)
    assert_equal [2..2, 6..6], changes.ranges_for("lib/日本語.rb")
    assert_equal [2..2, 6..6], changes.ranges_for("lib/日本語.rb".b)
    assert changes.match_lines?("lib/日本語.rb", 2, 2)
    assert changes.match_lines?("lib/日本語.rb".b, 6, 6)
    assert changes.include_file?("lib/バイナリ.rb")
    assert_equal [4..4], changes.ranges_for("lib/バイナリ.rb")
    assert changes.match_lines?("lib/バイナリ.rb", 4, 4)
    assert changes.include_file?("lib/新規.rb")
    assert changes.include_file?("lib/新規.rb".b)
    assert changes.untracked?("lib/新規.rb")
    assert changes.untracked?("lib/新規.rb".b)
    assert_equal :all, changes.ranges_for("lib/新規.rb")
    assert_equal :all, changes.ranges_for("lib/新規.rb".b)

    # Exclusive-end range normalization and invalid query guards
    assert_equal [1..2], changes.ranges_for("lib/excl.rb")
    assert changes.match_lines?("lib/excl.rb", 2, 2)
    refute changes.match_lines?("lib/excl.rb", 3, 3)
    refute changes.match_lines?("lib/a.rb", 5, 3)
    refute changes.match_lines?("lib/new.rb", 5, 3)
    refute changes.match_lines?("lib/new.rb", 0, 2)
    refute Rbymtnts::GitDiff.ranges_overlap?([1...3], 3, 3)
    refute Rbymtnts::GitDiff.ranges_overlap?([5..3], 3, 5)
    refute Rbymtnts::GitDiff.ranges_overlap?([1..5], 5, 3)
    refute Rbymtnts::GitDiff.ranges_overlap?([1..5], 0, 2)
    refute Rbymtnts::GitDiff.ranges_overlap?([0..2], 1, 1)
    assert Rbymtnts::GitDiff.ranges_overlap?([1..1], 1, 1)
    assert_nil Rbymtnts::GitDiff.normalize_range(1..)
    assert_nil Rbymtnts::GitDiff.normalize_range(..5)
    refute Rbymtnts::GitDiff.ranges_overlap?([1.., ..5], 2, 3)

    refute changes.untracked?("lib/a.rb")
    assert changes.untracked?("lib/new.rb")

    assert_equal [3..5, 10..10], changes.ranges_for("lib/a.rb")
    assert_equal :all, changes.ranges_for("lib/new.rb")
    assert_nil changes.ranges_for("lib/other.rb")

    # Overlap boundaries for tracked ranges 3..5 and 10..10
    refute changes.match_lines?("lib/a.rb", 1, 2)
    assert changes.match_lines?("lib/a.rb", 2, 3)
    assert changes.match_lines?("lib/a.rb", 4, 4)
    assert changes.match_lines?("lib/a.rb", 5, 7)
    refute changes.match_lines?("lib/a.rb", 6, 9)
    assert changes.match_lines?("lib/a.rb", 8, 12)
    refute changes.match_lines?("lib/a.rb", 11, 12)

    # Untracked matches any line range; unknown matches none
    assert changes.match_lines?("lib/new.rb", 1, 1)
    assert changes.match_lines?("lib/new.rb", 50, 60)
    refute changes.match_lines?("lib/other.rb", 1, 10)

    overlapping_mutation = build_mutation(file_path: "lib/a.rb", start_line: 2, end_line: 4)
    non_overlapping_mutation = build_mutation(file_path: "lib/a.rb", start_line: 6, end_line: 9)
    assert changes.match?(overlapping_mutation)
    refute changes.match?(non_overlapping_mutation)

    assert_predicate Rbymtnts::GitDiff::Changes.new, :empty?
    refute_predicate Rbymtnts::GitDiff::Changes.new(tracked: {"lib/a.rb" => [1..1]}), :empty?
    refute_predicate Rbymtnts::GitDiff::Changes.new(untracked: ["lib/u.rb"]), :empty?
  end

  def test_collect_base_and_uncommitted_in_real_git_repo_and_subdirectory
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        # Adversarial git config that must NOT break GitDiff
        run_git!(dir, "config", "diff.noprefix", "true")
        run_git!(dir, "config", "diff.mnemonicPrefix", "true")
        run_git!(dir, "config", "diff.renames", "false")
        run_git!(dir, "config", "diff.interHunkContext", "5")
        run_git!(dir, "config", "diff.suppressBlankEmpty", "true")
        run_git!(dir, "config", "core.quotepath", "true")
        run_git!(dir, "config", "color.diff", "always")

        write_file(dir, ".gitignore", "pkg/lib/ignored.rb\n")
        write_file(dir, "pkg/lib/base_only.rb", "def a\n  true\nend\n")
        write_file(dir, "pkg/lib/feature.rb", "def f\n  x = true\n\n  y = false\nend\n")
        write_file(dir, "pkg/lib/rename_me.rb", "def r\n  true\nend\n")
        write_file(dir, "outside.rb", "true\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # Branch feature from initial commit
        run_git!(dir, "checkout", "-b", "feature")
        # Advance main after branching
        run_git!(dir, "checkout", "main")
        write_file(dir, "pkg/lib/base_only.rb", "def a\n  false\nend\n")
        run_git!(dir, "add", "pkg/lib/base_only.rb")
        run_git!(dir, "commit", "-m", "advance main")

        # Return to feature and make committed, staged, unstaged, renamed, untracked, and ignored changes
        run_git!(dir, "checkout", "feature")
        write_file(dir, "pkg/lib/feature.rb", "def f\n  x = false\n\n  y = false\nend\n")
        run_git!(dir, "add", "pkg/lib/feature.rb")
        run_git!(dir, "commit", "-m", "feature commit")

        # Uncommitted: staged new file, unstaged edit, unchanged rename, untracked file, gitignored file
        write_file(dir, "pkg/lib/staged_new.rb", "def s\n  true\nend\n")
        run_git!(dir, "add", "pkg/lib/staged_new.rb")
        write_file(dir, "pkg/lib/feature.rb", "def f\n  x = false\n\n  y = true\nend\n")
        run_git!(dir, "mv", "pkg/lib/rename_me.rb", "pkg/lib/renamed.rb")
        write_file(dir, "pkg/lib/untracked.rb", "def u\n  true\nend\n")
        write_file(dir, "pkg/lib/ignored.rb", "def ig\n  true\nend\n")
        write_file(dir, "outside.rb", "false\n")

        # Adversarial GIT_DIFF_OPTS=--unified=3 must not inject unchanged line 3 into ranges
        ENV["GIT_DIFF_OPTS"] = "--unified=3"
        root_base = Rbymtnts::GitDiff.new(root: dir).collect(base: "main")
        refute root_base.include_file?("pkg/lib/base_only.rb"), "changes only on main must be excluded"
        assert_equal [2..2, 4..4], root_base.ranges_for("pkg/lib/feature.rb")
        assert_equal [1..3], root_base.ranges_for("pkg/lib/staged_new.rb")
        assert_equal :all, root_base.ranges_for("pkg/lib/untracked.rb")
        assert_equal Encoding::UTF_8, root_base.untracked.first.encoding
        refute root_base.include_file?("pkg/lib/renamed.rb"), "unchanged rename must be 0 lines even with diff.renames=false"
        refute root_base.include_file?("pkg/lib/ignored.rb"), ".gitignore file must be excluded"
        assert_equal [1..1], root_base.ranges_for("outside.rb")

        # Collect from subdirectory pkg/ with relative GIT_DIR / GIT_WORK_TREE / GIT_INDEX_FILE from a non-root cwd
        # and quoted colon-containing GIT_ALTERNATE_OBJECT_DIRECTORIES backed by an empty GIT_OBJECT_DIRECTORY
        caller_cwd = File.join(dir, "caller_cwd")
        empty_objects = File.join(dir, "empty_objects")
        alt_objects = File.join(dir, "alt:objects")
        FileUtils.mkdir_p([caller_cwd, empty_objects])
        FileUtils.cp_r(File.join(dir, ".git/objects"), alt_objects)

        sub_uncommitted = Dir.chdir(caller_cwd) do
          ENV["GIT_DIR"] = "../.git"
          ENV["GIT_WORK_TREE"] = ".."
          ENV["GIT_INDEX_FILE"] = "../.git/index"
          ENV["GIT_OBJECT_DIRECTORY"] = "../empty_objects"
          ENV["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = "\"#{alt_objects}\""
          Rbymtnts::GitDiff.new(root: File.join(dir, "pkg")).collect(uncommitted: true)
        end
        assert_equal [4..4], sub_uncommitted.ranges_for("lib/feature.rb")
        assert_equal [1..3], sub_uncommitted.ranges_for("lib/staged_new.rb")
        assert_equal :all, sub_uncommitted.ranges_for("lib/untracked.rb")
        refute sub_uncommitted.include_file?("lib/renamed.rb")
        refute sub_uncommitted.include_file?("lib/ignored.rb")
        refute sub_uncommitted.include_file?("outside.rb")

        # Absolute GIT_DIR / GIT_WORK_TREE / GIT_INDEX_FILE from another cwd must not be joined onto cwd
        abs_uncommitted = Dir.chdir(caller_cwd) do
          ENV["GIT_DIR"] = File.join(dir, ".git")
          ENV["GIT_WORK_TREE"] = dir
          ENV["GIT_INDEX_FILE"] = File.join(dir, ".git/index")
          ENV.delete("GIT_OBJECT_DIRECTORY")
          ENV.delete("GIT_ALTERNATE_OBJECT_DIRECTORIES")
          Rbymtnts::GitDiff.new(root: File.join(dir, "pkg")).collect(uncommitted: true)
        end
        assert_equal [4..4], abs_uncommitted.ranges_for("lib/feature.rb")
      end
    end
  end

  def test_parse_numstat_binary_entries_handles_binary_text_renames_tabs_and_malformed_tokens
    output = [
      "3\t1\tlib/text.rb",
      "-\t0\tlib/partial_added.rb",
      "0\t-\tlib/partial_deleted.rb",
      "1\t1\t",
      "lib/old_text.rb",
      "lib/new_text.rb",
      "-\t-\tlib/bin_mod.rb",
      "-\t-\t",
      "lib/old_bin.rb",
      "-\t-\tlib/new_bin.rb",
      "-\t-\tlib/tab\there.rb",
      "-\t-\tlib/日本語.rb",
      "malformed_without_tabs",
      "-\t-\tlib/after_no_tabs.rb",
      "-\tonly_one_tab",
      "-\t-\tlib/after_one_tab.rb",
      "-\t-\t",
      "",
      "lib/empty_old.rb",
      "-\t-\t",
      "lib/missing_new.rb",
      "",
      "-\t-\t",
      "lib/truncated_at_eof.rb"
    ].join("\0").b + "\0".b

    assert_equal(
      [
        [nil, "lib/bin_mod.rb"],
        ["lib/old_bin.rb", "-\t-\tlib/new_bin.rb"],
        [nil, "lib/tab\there.rb"],
        [nil, "lib/日本語.rb"],
        [nil, "lib/after_no_tabs.rb"],
        [nil, "lib/after_one_tab.rb"]
      ],
      Rbymtnts::GitDiff.parse_numstat_binary_entries(output)
    )
    assert_equal [], Rbymtnts::GitDiff.parse_numstat_binary_entries("-\t-\t\0")
    assert_equal [], Rbymtnts::GitDiff.parse_numstat_binary_entries("")
  end

  def test_collect_minus_diff_and_binary_attr_ruby_files_for_all_git_operations
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        write_file(dir, ".gitattributes", <<~ATTR)
          lib/minus_* -diff
          lib/bin_* binary
          lib/typechange_* -diff
        ATTR
        write_file(dir, "lib/minus_mod.rb", "def a\n  x = true\n  y = true\nend\n")
        write_file(dir, "lib/bin_mod.rb", "def b\n  x = true\n  y = true\nend\n")
        write_file(dir, "lib/minus_mod.html.erb", "<p>\n  <%= true %>\n</p>\n")
        write_file(dir, "lib/minus_ren_edit.rb", "a = 1\nb = 2\nc = 3\nd = 4\ne = 5\n")
        write_file(dir, "lib/bin_ren_edit.rb", "a = 1\nb = 2\nc = 3\nd = 4\ne = 5\n")
        write_file(dir, "lib/minus_ren_same.rb", "same1 = true\nsame2 = false\n")
        write_file(dir, "lib/bin_ren_same.rb", "same1 = true\nsame2 = false\n")
        write_file(dir, "lib/minus_del_hunk.rb", "def d\n  a = true\n  b = false\n  a\nend\n")
        write_file(dir, "lib/bin_del_hunk.rb", "def d\n  a = true\n  b = false\n  a\nend\n")
        write_file(dir, "lib/minus_deleted.rb", "def gone\n  true\nend\n")
        write_file(dir, "lib/bin_deleted.rb", "def gone\n  true\nend\n")
        File.symlink("minus_mod.rb", File.join(dir, "lib/typechange_sym_to_file.rb"))
        write_file(dir, "lib/typechange_file_to_sym.rb", "def old_file\n  true\nend\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # (a) modifications (changed line only)
        write_file(dir, "lib/minus_mod.rb", "def a\n  x = true\n  y = false\nend\n")
        write_file(dir, "lib/bin_mod.rb", "def b\n  x = false\n  y = true\nend\n")
        write_file(dir, "lib/minus_mod.html.erb", "<p>\n  <%= false %>\n</p>\n")
        # (b) newly staged files (all lines)
        write_file(dir, "lib/minus_staged.rb", "class MinusStaged\n  def self.label\n    \"minus\"\n  end\nend\n")
        write_file(dir, "lib/bin_staged.rb", "class BinStaged\n  def self.label\n    \"bin\"\n  end\nend\n")
        run_git!(dir, "add", "lib/minus_staged.rb", "lib/bin_staged.rb")
        # (c) rename + edit (changed line only)
        run_git!(dir, "mv", "lib/minus_ren_edit.rb", "lib/minus_ren_edited.rb")
        write_file(dir, "lib/minus_ren_edited.rb", "a = 1\nb = 2\nc = 3\nd = 4\ne = 50\n")
        run_git!(dir, "mv", "lib/bin_ren_edit.rb", "lib/bin_ren_edited.rb")
        write_file(dir, "lib/bin_ren_edited.rb", "a = 1\nb = 2\nc = 30\nd = 4\ne = 5\n")
        # (d) 100% unchanged renames (0 lines)
        run_git!(dir, "mv", "lib/minus_ren_same.rb", "lib/minus_ren_same2.rb")
        run_git!(dir, "mv", "lib/bin_ren_same.rb", "lib/bin_ren_same2.rb")
        # (e) delete-only hunk and file deletion (0 lines)
        write_file(dir, "lib/minus_del_hunk.rb", "def d\n  a = true\n  a\nend\n")
        write_file(dir, "lib/bin_del_hunk.rb", "def d\n  a = true\n  a\nend\n")
        run_git!(dir, "rm", "lib/minus_deleted.rb", "lib/bin_deleted.rb")
        # Typechanges: symlink -> binary regular file, binary regular file -> symlink
        File.delete(File.join(dir, "lib/typechange_sym_to_file.rb"))
        write_file(dir, "lib/typechange_sym_to_file.rb", "class SymNowFile\n  def self.answer\n    42\n  end\nend\n")
        File.delete(File.join(dir, "lib/typechange_file_to_sym.rb"))
        File.symlink("minus_mod.rb", File.join(dir, "lib/typechange_file_to_sym.rb"))

        target_paths = [
          "lib/minus_mod.rb",
          "lib/bin_mod.rb",
          "lib/minus_staged.rb",
          "lib/bin_staged.rb",
          "lib/minus_ren_edited.rb",
          "lib/bin_ren_edited.rb",
          "lib/minus_ren_same2.rb",
          "lib/bin_ren_same2.rb",
          "lib/minus_del_hunk.rb",
          "lib/bin_del_hunk.rb",
          "lib/typechange_sym_to_file.rb"
        ]

        changes = Rbymtnts::GitDiff.new(root: dir).collect(uncommitted: true, target_paths: target_paths)
        assert_equal [3..3], changes.ranges_for("lib/minus_mod.rb")
        assert_equal [2..2], changes.ranges_for("lib/bin_mod.rb")
        assert_equal [1..5], changes.ranges_for("lib/minus_staged.rb")
        assert_equal [1..5], changes.ranges_for("lib/bin_staged.rb")
        assert_equal [5..5], changes.ranges_for("lib/minus_ren_edited.rb")
        assert_equal [3..3], changes.ranges_for("lib/bin_ren_edited.rb")
        refute changes.include_file?("lib/minus_ren_same2.rb")
        refute changes.include_file?("lib/bin_ren_same2.rb")
        refute changes.include_file?("lib/minus_del_hunk.rb")
        refute changes.include_file?("lib/bin_del_hunk.rb")
        refute changes.include_file?("lib/minus_deleted.rb")
        refute changes.include_file?("lib/bin_deleted.rb")
        assert_equal [1..5], changes.ranges_for("lib/typechange_sym_to_file.rb")

        # Existing direct call signature (without target_paths) remains backward compatible
        compat_changes = Rbymtnts::GitDiff.new(root: dir).collect(uncommitted: true)
        assert_equal [3..3], compat_changes.ranges_for("lib/minus_mod.rb")
        assert_equal [2..2], compat_changes.ranges_for("lib/bin_mod.rb")
        assert_equal [2..2], compat_changes.ranges_for("lib/minus_mod.html.erb")
        assert_equal [1..5], compat_changes.ranges_for("lib/minus_staged.rb")
        assert_equal [5..5], compat_changes.ranges_for("lib/minus_ren_edited.rb")
        refute compat_changes.include_file?("lib/minus_ren_same2.rb")
        refute compat_changes.include_file?("lib/minus_del_hunk.rb")
        refute compat_changes.include_file?("lib/minus_deleted.rb")
      end
    end
  end

  def test_collect_raw_nul_ruby_files_after_and_before_commit
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        write_file(dir, "lib/with_nul_after.rb", "def a\n  x = true\n  y = true\nend\n__END__\n\x00data\n")
        write_file(dir, "lib/nul_only_in_base.rb", "def b\n  x = true\n  y = true\nend\n__END__\n\x00old\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # Edit line 3 while keeping raw NUL after __END__
        write_file(dir, "lib/with_nul_after.rb", "def a\n  x = true\n  y = false\nend\n__END__\n\x00data\n")
        # Remove raw NUL from working tree and edit line 2
        write_file(dir, "lib/nul_only_in_base.rb", "def b\n  x = false\n  y = true\nend\n")

        changes = Rbymtnts::GitDiff.new(root: dir).collect(
          uncommitted: true,
          target_paths: ["lib/with_nul_after.rb", "lib/nul_only_in_base.rb"]
        )
        assert_equal [3..3], changes.ranges_for("lib/with_nul_after.rb")
        assert_equal [2..2], changes.ranges_for("lib/nul_only_in_base.rb")
      end
    end
  end

  def test_collect_skips_extra_git_calls_for_text_only_and_skips_text_diff_for_non_target_binaries
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        write_file(dir, ".gitattributes", "lib/excluded.rb -diff\nlib/unchanged_ren.rb -diff\n")
        write_file(dir, "lib/text.rb", "def t\n  true\nend\n")
        write_file(dir, "lib/excluded.rb", "def ex\n  true\nend\n")
        write_file(dir, "lib/unchanged_ren.rb", "def r\n  true\nend\n")
        write_file(dir, "assets/logo.png", "\x89PNG\r\n\x1a\n\x00\x01".b)
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Text-only change (even adding literal "Binary files ..." text in hunk) + 100% unchanged -diff rename:
        #    Must NOT invoke --numstat or --text
        write_file(dir, "lib/text.rb", "def t\n  # Binary files a/x and b/x differ\n  false\nend\n")
        run_git!(dir, "mv", "lib/unchanged_ren.rb", "lib/unchanged_ren2.rb")

        git_diff_text_only = Rbymtnts::GitDiff.new(root: dir)
        recorded_text_only = record_capture_git_calls(git_diff_text_only)
        target_paths_called = false
        text_changes = git_diff_text_only.collect(
          uncommitted: true,
          target_paths: -> {
            target_paths_called = true
            ["lib/text.rb", "lib/unchanged_ren2.rb"]
          }
        )
        assert_equal [2..3], text_changes.ranges_for("lib/text.rb")
        refute text_changes.include_file?("lib/unchanged_ren2.rb")
        refute target_paths_called, "target_paths provider must not be called when stage 1 has no binary diff"
        refute recorded_text_only.any? { |args| args.include?("--numstat") }
        refute recorded_text_only.any? { |args| args.include?("--text") }

        # 2. Non-target binary asset only (after committing the unchanged rename):
        #    even without target_paths, --numstat runs but --text must NOT run
        run_git!(dir, "commit", "-m", "commit unchanged rename")
        write_file(dir, "assets/logo.png", "\x89PNG\r\n\x1a\n\x00\x02".b)
        git_diff_asset_only = Rbymtnts::GitDiff.new(root: dir)
        recorded_asset_only = record_capture_git_calls(git_diff_asset_only)
        asset_only_changes = git_diff_asset_only.collect(uncommitted: true)
        assert_equal [2..3], asset_only_changes.ranges_for("lib/text.rb")
        refute asset_only_changes.include_file?("assets/logo.png")
        assert recorded_asset_only.any? { |args| args.include?("--numstat") }
        refute recorded_asset_only.any? { |args| args.include?("--text") }

        # 3. Non-target binary asset AND excluded -diff .rb modified with target_paths:
        #    Stage 2a runs --numstat, but Stage 2b (--text) must NOT run
        write_file(dir, "lib/excluded.rb", "def ex\n  false\nend\n")

        git_diff_non_target = Rbymtnts::GitDiff.new(root: dir)
        recorded_non_target = record_capture_git_calls(git_diff_non_target)
        non_target_changes = git_diff_non_target.collect(
          uncommitted: true,
          target_paths: ["lib/text.rb"]
        )
        assert_equal [2..3], non_target_changes.ranges_for("lib/text.rb")
        refute non_target_changes.include_file?("lib/excluded.rb")
        refute non_target_changes.include_file?("assets/logo.png")
        assert recorded_non_target.any? { |args| args.include?("--numstat") }
        refute recorded_non_target.any? { |args| args.include?("--text") }
      end
    end
  end

  def test_collect_binary_ruby_files_with_special_paths_relative_subdir_non_english_locale_and_chunking
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        run_git!(dir, "config", "core.quotepath", "true")
        run_git!(dir, "config", "diff.renames", "false")
        write_file(dir, ".gitattributes", "*.rb -diff\npkg/lib/dir_collision -diff\n")
        write_file(dir, "pkg/lib/my file.rb", "a = true\nb = true\n")
        write_file(dir, "pkg/lib/a and b.rb", "a = true\nb = true\n")
        write_file(dir, "pkg/lib/[glob]*.rb", "a = true\nb = true\n")
        write_file(dir, "pkg/lib/g.rb", "untargeted_glob_match = true\n")
        write_file(dir, "pkg/lib/q?.rb", "a = true\nb = true\n")
        write_file(dir, "pkg/:root_colon.rb", "a = true\nb = true\n")
        write_file(dir, "pkg/lib/:colon.rb", "a = true\nb = true\n")
        write_file(dir, "pkg/lib/日本語.rb", "a = true\nb = true\n")
        write_file(dir, "pkg/lib/old space and [1].rb", "l1 = 1\nl2 = 2\nl3 = 3\nl4 = 4\n")
        write_file(dir, "pkg/lib/dir_collision", "d1 = 1\nd2 = 2\nd3 = 3\nd4 = 4\nd5 = 5\n")
        write_file(dir, "outside_bin.rb", "out = true\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        write_file(dir, "pkg/lib/my file.rb", "a = true\nb = false\n")
        write_file(dir, "pkg/lib/a and b.rb", "a = false\nb = true\n")
        write_file(dir, "pkg/lib/[glob]*.rb", "a = true\nb = false\n")
        write_file(dir, "pkg/lib/g.rb", "untargeted_glob_match = false\n")
        write_file(dir, "pkg/lib/q?.rb", "a = false\nb = true\n")
        write_file(dir, "pkg/:root_colon.rb", "a = true\nb = false\n")
        write_file(dir, "pkg/lib/:colon.rb", "a = true\nb = false\n")
        write_file(dir, "pkg/lib/日本語.rb", "a = false\nb = true\n")
        run_git!(dir, "mv", "pkg/lib/old space and [1].rb", "pkg/lib/new space and [2].rb")
        write_file(dir, "pkg/lib/new space and [2].rb", "l1 = 1\nl2 = 2\nl3 = 3\nl4 = 40\n")
        # File renamed while its old path becomes a directory containing an untargeted file:
        # git diff --text -- lib/dir_collision lib/dir_collision_moved.rb also emits lib/dir_collision/child.rb
        run_git!(dir, "mv", "pkg/lib/dir_collision", "pkg/lib/dir_collision_moved.rb")
        write_file(dir, "pkg/lib/dir_collision_moved.rb", "d1 = 1\nd2 = 2\nd3 = 3\nd4 = 4\nd5 = 50\n")
        write_file(dir, "pkg/lib/dir_collision/child.rb", "child = true\n")
        run_git!(dir, "add", "pkg/lib/dir_collision/child.rb")
        write_file(dir, "outside_bin.rb", "out = false\n")

        targets = [
          "lib/my file.rb",
          "lib/a and b.rb",
          "lib/[glob]*.rb",
          "lib/q?.rb",
          ":root_colon.rb",
          "lib/:colon.rb",
          "lib/日本語.rb",
          "lib/new space and [2].rb",
          "lib/dir_collision_moved.rb"
        ]

        # Test under non-English locale AND adversarial pathspec env vars from subdirectory
        saved_env = %w[LC_ALL LANG LANGUAGE GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS]
          .each_with_object({}) { |k, h| h[k] = ENV[k] if ENV.key?(k) }
        begin
          ENV["LC_ALL"] = "ja_JP.UTF-8"
          ENV["LANG"] = "ja_JP.UTF-8"
          ENV["LANGUAGE"] = "ja"
          ENV["GIT_LITERAL_PATHSPECS"] = "1"
          ENV["GIT_GLOB_PATHSPECS"] = "1"
          ENV["GIT_NOGLOB_PATHSPECS"] = "1"
          ENV["GIT_ICASE_PATHSPECS"] = "1"

          sub_diff = Rbymtnts::GitDiff.new(root: File.join(dir, "pkg"))
          changes = sub_diff.collect(uncommitted: true, target_paths: targets.to_set)

          assert_equal [2..2], changes.ranges_for("lib/my file.rb")
          assert_equal [1..1], changes.ranges_for("lib/a and b.rb")
          assert_equal [2..2], changes.ranges_for("lib/[glob]*.rb")
          refute changes.include_file?("lib/g.rb"), "literal pathspec must not expand [glob]* to match sibling files"
          assert_equal [1..1], changes.ranges_for("lib/q?.rb")
          assert_equal [2..2], changes.ranges_for(":root_colon.rb")
          assert_equal [2..2], changes.ranges_for("lib/:colon.rb")
          assert_equal [1..1], changes.ranges_for("lib/日本語.rb")
          assert_equal [4..4], changes.ranges_for("lib/new space and [2].rb")
          assert_equal [5..5], changes.ranges_for("lib/dir_collision_moved.rb")
          refute changes.include_file?("lib/dir_collision/child.rb"), "stage 2 must not leak untargeted paths matched via old_path prefix"
          refute changes.include_file?("outside_bin.rb")

          # Verify chunking keeps rename pairs together across multiple --text invocations
          chunked_diff = Rbymtnts::GitDiff.new(root: File.join(dir, "pkg"))
          chunked_diff.define_singleton_method(:chunk_pathspecs) do |entries, max_bytes: 60|
            super(entries, max_bytes: 60)
          end
          recorded = record_capture_git_calls(chunked_diff)
          chunked_changes = chunked_diff.collect(uncommitted: true, target_paths: targets)
          text_calls = recorded.select { |args| args.include?("--text") }
          assert_operator text_calls.size, :>, 1, "Expected multiple chunked git diff --text invocations"
          assert_equal [4..4], chunked_changes.ranges_for("lib/new space and [2].rb")
          assert_equal [2..2], chunked_changes.ranges_for("lib/my file.rb")
          assert_equal [1..1], chunked_changes.ranges_for("lib/日本語.rb")

          # Direct boundary verification of chunk_pathspecs packing, splitting, dedup, and oversized entries
          assert_equal [], sub_diff.send(:chunk_pathspecs, [], max_bytes: 10)
          # "a.rb" (5 bytes) + "b.rb" (5 bytes) == 10 fits in 1 chunk; "c.rb" (5) pushes to next chunk
          assert_equal(
            [["a.rb", "b.rb"], ["c.rb"]],
            sub_diff.send(:chunk_pathspecs, [[nil, "a.rb"], [nil, "b.rb"], [nil, "c.rb"]], max_bytes: 10)
          )
          # Deduplicate shared path within a chunk and identical old/new path
          assert_equal(
            [["a.rb", "b.rb"]],
            sub_diff.send(:chunk_pathspecs, [["a.rb", "a.rb"], ["a.rb", "b.rb"]], max_bytes: 10)
          )
          # Rename pair stays intact in next chunk and oversized single entry is not dropped or preceded by []
          assert_equal(
            [["very_long_single_file.rb"], ["old1.rb", "new1.rb"]],
            sub_diff.send(:chunk_pathspecs, [[nil, "very_long_single_file.rb"], ["old1.rb", "new1.rb"]], max_bytes: 12)
          )
        ensure
          %w[LC_ALL LANG LANGUAGE GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS].each do |k|
            if saved_env.key?(k)
              ENV[k] = saved_env[k]
            else
              ENV.delete(k)
            end
          end
        end
      end
    end
  end

  def test_collect_error_cases
    with_clean_git_env do
      # Nonexistent root
      assert_raises(Rbymtnts::ConfigError) { Rbymtnts::GitDiff.new(root: "/nonexistent_rbymtnts_dir_xyz") }

      Dir.mktmpdir do |dir|
        diff = Rbymtnts::GitDiff.new(root: dir)

        # Invalid option combinations
        err_both = assert_raises(Rbymtnts::ConfigError) { diff.collect(base: "main", uncommitted: true) }
        assert_equal "Cannot specify both --base and --uncommitted", err_both.message
        err_neither = assert_raises(Rbymtnts::ConfigError) { diff.collect }
        assert_equal "Either --base or --uncommitted must be specified", err_neither.message
        err_blank = assert_raises(Rbymtnts::ConfigError) { diff.collect(base: "   ") }
        assert_equal "base must be a non-empty string", err_blank.message
        err_non_string = assert_raises(Rbymtnts::ConfigError) { diff.collect(base: 123) }
        assert_equal "base must be a non-empty string", err_non_string.message

        # Non-git directory
        err = assert_raises(Rbymtnts::GitError) { diff.collect(uncommitted: true) }
        assert_match(/Not a git repository: .+\(.+\)/, err.message)
        err_base_non_git = assert_raises(Rbymtnts::GitError) { diff.collect(base: "main") }
        assert_match(/Not a git repository: .+\(.+\)/, err_base_non_git.message)

        # Initialized git repo with no commits yet (unborn HEAD)
        init_git_repo(dir)
        # Inside .git directory itself: git rev-parse --is-inside-work-tree exits 0 with "false"
        dot_git_err = assert_raises(Rbymtnts::GitError) do
          Rbymtnts::GitDiff.new(root: File.join(dir, ".git")).collect(uncommitted: true)
        end
        assert_equal "Not a git repository: #{File.join(dir, ".git")}", dot_git_err.message

        err_unborn = assert_raises(Rbymtnts::GitError) { diff.collect(uncommitted: true) }
        assert_match(/Invalid git ref 'HEAD': .+/, err_unborn.message)

        # Create initial commit
        write_file(dir, "lib/a.rb", "true\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "init")

        # Invalid ref and flag-like ref
        err_ref = assert_raises(Rbymtnts::GitError) { diff.collect(base: "nonexistent_branch") }
        assert_match(/Invalid git ref 'nonexistent_branch': .+/, err_ref.message)

        err_flag = assert_raises(Rbymtnts::GitError) { diff.collect(base: "--all") }
        assert_match(/Invalid git ref '--all': ref cannot start with '-'/, err_flag.message)

        # Unrelated history (orphan branch -> merge-base fails with empty stderr)
        run_git!(dir, "checkout", "--orphan", "unrelated_orphan")
        write_file(dir, "lib/orphan.rb", "false\n")
        run_git!(dir, "add", "lib/orphan.rb")
        run_git!(dir, "commit", "-m", "orphan init")

        err_mb = assert_raises(Rbymtnts::GitError) { diff.collect(base: "main") }
        assert_match(/Failed to compute merge-base between 'main' and HEAD: no common ancestor found/, err_mb.message)

        # git diff non-zero exit after rev-parse succeeds -> GitError (must not silently return empty diff)
        run_git!(dir, "config", "diff.algorithm", "invalid_algo")
        err_diff = assert_raises(Rbymtnts::GitError) { diff.collect(uncommitted: true) }
        assert_match(/git diff failed: .+/, err_diff.message)

        # Empty-string GIT_DIR must be ignored by git_env rather than resolved against Dir.pwd
        ENV["GIT_DIR"] = ""
        sanitized_env = diff.send(:git_env)
        refute sanitized_env.key?("GIT_DIR")
        assert_equal "", sanitized_env["GIT_DIFF_OPTS"]
        assert_equal "C", sanitized_env["LC_ALL"]
        assert_equal "", sanitized_env["LANGUAGE"]
        %w[GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS].each do |key|
          assert_equal "0", sanitized_env[key]
        end

        # Fallback messages when git exits non-zero with empty stderr vs non-empty stderr
        ok_status = Struct.new(:exitstatus) { def success? = true }.new(0)
        fail_status = Struct.new(:exitstatus) { def success? = false }.new(128)

        stub_commit_empty = Rbymtnts::GitDiff.new(root: dir)
        stub_commit_empty.define_singleton_method(:capture_git) { |*_args| ["", "", fail_status] }
        err_commit_empty = assert_raises(Rbymtnts::GitError) { stub_commit_empty.send(:resolve_commit, "main") }
        assert_equal "Invalid git ref 'main': could not resolve commit", err_commit_empty.message

        stub_commit_msg = Rbymtnts::GitDiff.new(root: dir)
        stub_commit_msg.define_singleton_method(:capture_git) { |*_args| ["", "fatal: bad ref\n", fail_status] }
        err_commit_msg = assert_raises(Rbymtnts::GitError) { stub_commit_msg.send(:resolve_commit, "main") }
        assert_equal "Invalid git ref 'main': fatal: bad ref", err_commit_msg.message

        stub_mb_msg = Rbymtnts::GitDiff.new(root: dir)
        mb_calls = 0
        stub_mb_msg.define_singleton_method(:capture_git) do |*_args|
          mb_calls += 1
          (mb_calls <= 2) ? ["abc123\n", "", ok_status] : ["", "fatal: mb error\n", fail_status]
        end
        err_mb_msg = assert_raises(Rbymtnts::GitError) { stub_mb_msg.send(:resolve_merge_base, "main") }
        assert_equal "Failed to compute merge-base between 'main' and HEAD: fatal: mb error", err_mb_msg.message

        stub_run_empty = Rbymtnts::GitDiff.new(root: dir)
        stub_run_empty.define_singleton_method(:capture_git) { |*_args| ["", "", fail_status] }
        err_run_empty = assert_raises(Rbymtnts::GitError) { stub_run_empty.send(:run_git, "diff") }
        assert_equal "git diff failed: exited with status 128", err_run_empty.message

        stub_run_msg = Rbymtnts::GitDiff.new(root: dir)
        stub_run_msg.define_singleton_method(:capture_git) { |*_args| ["", "fatal: diff oops\n", fail_status] }
        err_run_msg = assert_raises(Rbymtnts::GitError) { stub_run_msg.send(:run_git, "diff") }
        assert_equal "git diff failed: fatal: diff oops", err_run_msg.message
      end
    end
  end

  private

  def record_capture_git_calls(git_diff)
    calls = []
    git_diff.define_singleton_method(:capture_git) do |*args|
      calls << args
      super(*args)
    end
    calls
  end

  def write_file(root, rel_path, content)
    full = File.join(root, rel_path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end

  def build_mutation(file_path:, start_line:, end_line:)
    Rbymtnts::Mutation.new(
      file_path: file_path,
      mutator: "boolean",
      start_offset: 0,
      end_offset: 4,
      start_line: start_line,
      end_line: end_line,
      original: "true",
      replacement: "false",
      before_lines: ["true"],
      after_lines: ["false"]
    )
  end
end
