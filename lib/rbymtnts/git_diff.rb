# frozen_string_literal: true

require "open3"
require "pathname"

module Rbymtnts
  class GitDiff
    HUNK_HEADER = /\A@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/n
    DIFF_HEADER = "diff --git ".b
    PLUS_HEADER = "+++ ".b
    DEV_NULL = File.join("", "dev", "null").b
    B_PREFIX = "b/".b
    OCTAL_PREFIX = /\A[0-7]{1,3}/n
    GIT_PATH_ENV_VARS = %w[
      GIT_DIR
      GIT_WORK_TREE
      GIT_INDEX_FILE
      GIT_OBJECT_DIRECTORY
      GIT_COMMON_DIR
    ].freeze

    SIMPLE_ESCAPES = {
      "a".b => "\a".b,
      "b".b => "\b".b,
      "f".b => "\f".b,
      "n".b => "\n".b,
      "r".b => "\r".b,
      "t".b => "\t".b,
      "v".b => "\v".b,
      "\\".b => "\\".b,
      "\"".b => "\"".b
    }.freeze

    class Changes
      attr_reader :tracked, :untracked

      def initialize(tracked: {}, untracked: [])
        untracked_set = Set.new #: Set[String]
        untracked_bytes = Set.new #: Set[String]
        untracked.each do |path|
          byte_key = path.b.freeze
          next unless untracked_bytes.add?(byte_key)

          untracked_set.add(path.dup.freeze)
        end
        @untracked = untracked_set.freeze
        @untracked_bytes = untracked_bytes.freeze

        canonical_keys = {} #: Hash[String, String]
        merged_ranges = {} #: Hash[String, Array[Range[Integer]]]
        tracked.each do |path, ranges|
          byte_key = path.b.freeze
          next if @untracked_bytes.include?(byte_key)

          normalized = ranges.filter_map { |range| GitDiff.normalize_range(range) }
          next if normalized.empty?

          canonical_keys[byte_key] ||= path.dup.freeze
          (merged_ranges[byte_key] ||= []).concat(normalized)
        end

        tracked_map = {} #: Hash[String, Array[Range[Integer]]]
        tracked_bytes = {} #: Hash[String, Array[Range[Integer]]]
        merged_ranges.each do |byte_key, ranges|
          frozen_ranges = ranges.freeze
          tracked_map[canonical_keys.fetch(byte_key)] = frozen_ranges
          tracked_bytes[byte_key] = frozen_ranges
        end
        @tracked = tracked_map.freeze
        @tracked_bytes = tracked_bytes.freeze
      end

      def include_file?(rel_path)
        byte_key = rel_path.b
        @untracked_bytes.include?(byte_key) || @tracked_bytes.key?(byte_key)
      end

      def untracked?(rel_path)
        @untracked_bytes.include?(rel_path.b)
      end

      def ranges_for(rel_path)
        byte_key = rel_path.b
        return :all if @untracked_bytes.include?(byte_key)

        @tracked_bytes[byte_key]
      end

      def match_lines?(rel_path, start_line, end_line)
        return false if start_line < 1 || end_line < start_line

        byte_key = rel_path.b
        return true if @untracked_bytes.include?(byte_key)

        ranges = @tracked_bytes[byte_key]
        return false unless ranges

        GitDiff.ranges_overlap?(ranges, start_line, end_line)
      end

      def match?(mutation)
        match_lines?(mutation.file_path, mutation.start_line, mutation.end_line)
      end

      def empty?
        @tracked.empty? && @untracked.empty?
      end
    end

    def self.normalize_range(range)
      start_line = range.begin
      end_line = range.end
      return nil if start_line.nil? || end_line.nil?

      inclusive_end = range.exclude_end? ? end_line - 1 : end_line
      return nil if start_line < 1 || inclusive_end < start_line

      start_line..inclusive_end
    end

    def self.ranges_overlap?(ranges, start_line, end_line)
      return false if start_line < 1 || end_line < start_line

      ranges.any? do |range|
        range_begin = range.begin
        range_end = range.end
        next false if range_begin.nil? || range_end.nil?

        inclusive_end = range.exclude_end? ? range_end - 1 : range_end
        range_begin.between?(1, inclusive_end) && range_begin <= end_line && start_line <= inclusive_end
      end
    end

    def self.parse_diff(diff_text)
      ranges_by_file = {} #: Hash[String, Array[Range[Integer]]]
      current_file = nil #: String?
      new_remaining = 0
      new_line = 0
      run_start = nil #: Integer?

      flush_run = -> do
        if current_file && run_start
          (ranges_by_file[current_file] ||= []) << (run_start..(new_line - 1))
        end
        run_start = nil
      end

      diff_text.b.each_line do |raw_line|
        line = raw_line.chomp("\n".b) # rbymtnts:disable string_literal -- each_line yields at most one trailing line break, so chomp("") is equivalent
        if new_remaining > 0
          first_byte = line.getbyte(0)
          if first_byte == 43 # '+'
            run_start ||= new_line
            new_line += 1
            new_remaining -= 1
            flush_run.call if new_remaining == 0
            next
          elsif first_byte == 32 || first_byte.nil? # ' ' or blank context (chomp strips \r?\n)
            flush_run.call
            new_line += 1
            new_remaining -= 1
            next
          elsif first_byte == 45 || first_byte == 92 # '-', '\\'
            next
          else
            flush_run.call
            new_remaining = 0
          end
        end

        if line.start_with?(DIFF_HEADER)
          current_file = nil
        elsif line.start_with?(PLUS_HEADER)
          current_file = parse_plus_path(line)
        elsif (hunk = parse_hunk_header(line))
          new_start, new_count = hunk
          new_line = new_start
          has_new_lines = new_start > 0 &&
            new_count > 0 # rbymtnts:disable comparison -- new_count >= 0 still yields 0 when new_count == 0
          new_remaining = has_new_lines ? new_count : 0
          run_start = nil
        end
      end

      flush_run.call
      ranges_by_file
    end

    def self.parse_hunk_header(line)
      match = HUNK_HEADER.match(line)
      return nil unless match

      new_start = match[3].to_i
      new_count = match[4] ? match[4].to_i : 1
      [new_start, new_count]
    end
    private_class_method :parse_hunk_header

    def self.parse_plus_path(line)
      raw = line.b.chomp.byteslice(PLUS_HEADER.bytesize..) || "".b

      path_bytes = if raw.getbyte(0) == 34 # '"'
        unquote_c_path(raw)
      else
        tab_idx = raw.index("\t".b)
        tab_idx ? (raw.byteslice(0, tab_idx) || "".b) : raw
      end

      return nil if path_bytes.nil? || path_bytes == DEV_NULL

      stripped = path_bytes.start_with?(B_PREFIX) ? (path_bytes.byteslice(B_PREFIX.bytesize..) || "".b) : path_bytes
      return nil if stripped.empty?

      decode_path(stripped)
    end

    def self.unquote_c_path(raw)
      out = String.new(encoding: Encoding::ASCII_8BIT)
      i = 1

      while (byte = raw.getbyte(i))
        if byte == 34 # '"'
          return out
        elsif byte == 92 # '\\'
          i += 1
          break unless raw.getbyte(i) # rbymtnts:disable conditional -- loop terminates cleanly and returns nil at EOF

          esc = raw.byteslice(i, 1) || "".b
          if (mapped = SIMPLE_ESCAPES[esc])
            out << mapped
            i += 1
          elsif (octal = (raw.byteslice(i, 3) || "".b).slice(OCTAL_PREFIX))
            out << (octal.to_i(8) & 0xff)
            i += octal.bytesize
          else
            out << esc
            i += 1
          end
        else
          out << byte
          i += 1 # rbymtnts:disable numeric_literal -- variable-stride byte scanner advance; mutating 1 to 0 causes infinite loop
        end
      end

      nil
    end
    private_class_method :unquote_c_path

    def self.decode_path(bytes)
      utf8 = bytes.dup.force_encoding(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8 : bytes.dup
    end

    def initialize(root: Dir.pwd)
      @root = File.expand_path(root)
      @real_root = begin
        File.realpath(@root)
      rescue SystemCallError => e
        raise ConfigError, "Root directory not found: #{root} (#{e.message})"
      end
    end

    def collect(base: nil, uncommitted: false)
      if !base.nil? && uncommitted
        raise ConfigError, "Cannot specify both --base and --uncommitted"
      end
      if !base.nil? && (!base.is_a?(String) || base.strip.empty?)
        raise ConfigError, "base must be a non-empty string"
      end

      target_commit = if uncommitted
        ensure_git_work_tree!
        resolve_commit("HEAD")
      elsif base
        ensure_git_work_tree!
        resolve_merge_base(base)
      else
        raise ConfigError, "Either --base or --uncommitted must be specified"
      end

      diff_output = run_git(
        "diff",
        "--unified=0",
        "--inter-hunk-context=0",
        "--no-color",
        "--no-ext-diff",
        "--no-textconv",
        "-M",
        "--src-prefix=a/",
        "--dst-prefix=b/",
        "--relative",
        target_commit,
        "--",
        git_options: ["-c", "diff.suppressBlankEmpty=false"]
      )
      tracked = self.class.parse_diff(diff_output)
      untracked = list_untracked_files

      Changes.new(tracked: tracked, untracked: untracked)
    end

    private

    def ensure_git_work_tree!
      stdout, stderr, status = capture_git("rev-parse", "--is-inside-work-tree")
      return if status.success? && stdout.strip == "true"

      detail = format_stderr(stderr)
      message = "Not a git repository: #{@root}"
      message = "#{message} (#{detail})" unless detail.empty?
      raise GitError, message
    end

    def resolve_commit(ref)
      if ref.start_with?("-")
        raise GitError, "Invalid git ref '#{ref}': ref cannot start with '-'"
      end

      stdout, stderr, status = capture_git("rev-parse", "--verify", "#{ref}^{commit}")
      unless status.success?
        detail = format_stderr(stderr)
        reason = detail.empty? ? "could not resolve commit" : detail
        raise GitError, "Invalid git ref '#{ref}': #{reason}"
      end

      stdout.strip
    end

    def resolve_merge_base(base)
      base_commit = resolve_commit(base)
      head_commit = resolve_commit("HEAD")
      stdout, stderr, status = capture_git("merge-base", base_commit, head_commit)
      unless status.success?
        detail = format_stderr(stderr)
        reason = detail.empty? ? "no common ancestor found" : detail
        raise GitError, "Failed to compute merge-base between '#{base}' and HEAD: #{reason}"
      end

      stdout.strip
    end

    def list_untracked_files
      output = run_git("ls-files", "--others", "--exclude-standard", "-z")
      output.b.split("\0".b).map { |entry| self.class.decode_path(entry) }
    end

    def run_git(subcommand, *args, git_options: [])
      stdout, stderr, status = capture_git(*git_options, subcommand, *args)
      return stdout if status.success?

      detail = format_stderr(stderr)
      reason = detail.empty? ? "exited with status #{status.exitstatus}" : detail
      raise GitError, "git #{subcommand} failed: #{reason}"
    end

    def capture_git(*args)
      Open3.capture3(git_env, "git", "-C", @real_root, *args, binmode: true) # rbymtnts:disable boolean -- cross-platform CRLF/encoding safety (equivalent under default UTF-8 external / nil internal encoding)
    rescue SystemCallError => e
      raise GitError, "Failed to run git: #{e.message}"
    end

    def git_env
      env = {"GIT_DIFF_OPTS" => ""} #: Hash[String, String]
      cwd = nil #: String?

      GIT_PATH_ENV_VARS.each do |key|
        val = ENV[key]
        next if val.nil? || val.empty? || Pathname.new(val).absolute?

        base_dir = cwd || (cwd = Dir.pwd)
        env[key] = File.join(base_dir, val)
      end

      env
    end

    def format_stderr(stderr)
      Mutation.utf8_display(stderr).strip
    end
  end
end
