# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module Rbymtnts
  class Workspace
    attr_reader :dir, :source_root

    def self.open(source_root, copy_exclude: Config::DEFAULT_COPY_EXCLUDE, check_cancelled: nil)
      dir = Dir.mktmpdir("rbymtnts-") # rbymtnts:disable string_literal -- internal temp directory prefix
      workspace = new(source_root: source_root, dir: dir, copy_exclude: copy_exclude)
      populated = false

      begin
        if check_cancelled
          workspace.populate(check_cancelled: check_cancelled)
        else
          workspace.populate
        end
        populated = true
        return workspace unless block_given?

        yield workspace
      ensure
        workspace.cleanup if block_given? || !populated
      end
    end

    def initialize(source_root:, dir:, copy_exclude: Config::DEFAULT_COPY_EXCLUDE)
      @source_root = File.expand_path(source_root)
      @dir = File.expand_path(dir)
      @exclude_matcher = PathMatcher.new(copy_exclude, dotmatch: true)
      @cleaned_up = false
    end

    def populate(check_cancelled: nil)
      real_dir = Dir.exist?(@dir) ? File.realpath(@dir) : nil # rbymtnts:disable conditional -- populate requires existing target directory
      copy_tree(@source_root, @dir, nil, real_dir, check_cancelled)
      self
    end

    def with_mutation(relative_path, mutated_bytes)
      target = resolve_target(relative_path)
      original_bytes = File.binread(target)
      original_mode = File.stat(target).mode & 0o777
      was_readonly = (original_mode & 0o200) == 0 # rbymtnts:disable numeric_literal -- 0o200 -> 0 makes was_readonly always true, equivalent to chmod no-op on writable files

      File.chmod(original_mode | 0o200, target) if was_readonly # rbymtnts:disable conditional -- true branch equivalent: chmod with unchanged mode is a no-op
      begin
        write_with_fresh_mtime(target, mutated_bytes)
        yield
      ensure
        write_with_fresh_mtime(target, original_bytes)
        File.chmod(original_mode, target) if was_readonly # rbymtnts:disable conditional -- true branch equivalent: chmod with unchanged mode is a no-op
      end
    end

    def cleanup
      return if @cleaned_up # rbymtnts:disable conditional -- false branch equivalent: idempotent cleanup guard

      @cleaned_up = true # rbymtnts:disable boolean -- idempotent cleanup guard
      FileUtils.rm_rf(@dir) if Dir.exist?(@dir) # rbymtnts:disable conditional -- true branch equivalent: rm_rf on missing directory is a no-op
    end

    private

    def copy_tree(src_dir, dst_dir, rel_prefix, real_workspace_dir, check_cancelled)
      Dir.children(src_dir).sort.each do |entry|
        check_cancelled&.call
        rel_path = rel_prefix ? "#{rel_prefix}/#{entry}" : entry
        src_path = File.join(src_dir, entry)
        stat = File.lstat(src_path)
        next if @exclude_matcher.match?(rel_path, directory: stat.directory?)

        dst_path = File.join(dst_dir, entry)

        if stat.symlink?
          File.symlink(File.readlink(src_path), dst_path)
        elsif stat.directory?
          next if real_workspace_dir && File.realpath(src_path) == real_workspace_dir

          Dir.mkdir(dst_path)
          copy_tree(src_path, dst_path, rel_path, real_workspace_dir, check_cancelled)
        elsif stat.file?
          FileUtils.copy_file(src_path, dst_path)
          File.chmod(stat.mode & 0o777, dst_path)
        end
      end
    end

    def resolve_target(relative_path)
      target = File.expand_path(relative_path, @dir)
      unless target.start_with?("#{@dir}/")
        raise ExecutionError, "Mutation target is outside workspace: #{relative_path}"
      end

      if File.symlink?(target)
        raise ExecutionError, "Refusing to mutate symlink target: #{relative_path}"
      end

      real_dir = File.realpath(@dir)
      real_target = File.realpath(target)
      unless real_target.start_with?("#{real_dir}/")
        raise ExecutionError, "Mutation target resolves outside workspace: #{relative_path}"
      end

      real_target
    end

    def write_with_fresh_mtime(target, bytes)
      previous_sec = File.stat(target).mtime.to_i
      File.binwrite(target, bytes)
      next_sec = [File.stat(target).mtime.to_i, previous_sec + 1].max
      File.utime(next_sec, next_sec, target)
    end
  end
end
