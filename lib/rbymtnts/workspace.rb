# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module Rbymtnts
  class Workspace
    COW_POLL_INTERVAL = 0.02 # rbymtnts:disable numeric_literal -- internal CoW subprocess polling cadence
    COW_KILL_GRACE = 0.2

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

    def self.clone_from(source_root, check_cancelled: nil)
      container_dir = Dir.mktmpdir("rbymtnts-") # rbymtnts:disable string_literal -- internal temp directory prefix
      target_dir = File.join(container_dir, "workspace")
      workspace = new(source_root: source_root, dir: target_dir, copy_exclude: [], cleanup_root: container_dir)
      populated = false

      begin
        workspace.populate_clone(check_cancelled: check_cancelled)
        populated = true
        return workspace unless block_given?

        yield workspace
      ensure
        workspace.cleanup if block_given? || !populated
      end
    end

    def initialize(source_root:, dir:, copy_exclude: Config::DEFAULT_COPY_EXCLUDE, cleanup_root: nil)
      @source_root = File.expand_path(source_root)
      @dir = File.expand_path(dir)
      @cleanup_root = cleanup_root ? File.expand_path(cleanup_root) : @dir
      @exclude_matcher = PathMatcher.new(copy_exclude, dotmatch: true)
      @cleaned_up = false
    end

    def populate(check_cancelled: nil)
      real_skip = Dir.exist?(@cleanup_root) ? File.realpath(@cleanup_root) : nil # rbymtnts:disable conditional -- populate requires existing cleanup root directory
      copy_tree(@source_root, @dir, nil, real_skip, check_cancelled)
      self
    end

    def populate_clone(check_cancelled: nil)
      check_cancelled&.call
      if File.exist?(@dir) || File.symlink?(@dir)
        if File.symlink?(@dir) || !Dir.empty?(@dir)
          raise ExecutionError, "Clone destination must be an empty directory: #{@dir}"
        end
        return populate(check_cancelled: check_cancelled)
      end

      # Removing partial cp output assumes the parent is a dedicated cleanup directory.
      if File.dirname(@dir) == @cleanup_root
        return self if clone_with_cow(check_cancelled)

        remove_tree(@dir)
      end
      Dir.mkdir(@dir)
      populate(check_cancelled: check_cancelled)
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
      remove_tree(@cleanup_root)
    end

    private

    def clone_with_cow(check_cancelled)
      real_source = File.realpath(@source_root)
      return false if inside_directory?(@cleanup_root, real_source)

      cmd = cow_clone_command(real_source, @dir)
      return false if cmd.nil?

      pid, wait_thread = spawn_cow_process(cmd)
      return false unless pid && wait_thread

      status = nil #: Process::Status?
      begin
        while wait_thread.join(COW_POLL_INTERVAL).nil?
          check_cancelled&.call
        end
        status = wait_thread.value
      ensure
        terminate_process_group(pid, wait_thread) if wait_thread.alive?
      end

      check_cancelled&.call
      status&.success? == true && Dir.exist?(@dir)
    end

    def inside_directory?(path, parent_real_dir)
      return false unless Dir.exist?(path)

      real_path = File.realpath(path)
      real_path == parent_real_dir || real_path.start_with?("#{parent_real_dir}/")
    end

    def cow_clone_command(src, dst, platform: RUBY_PLATFORM)
      if platform.include?("darwin")
        ["cp", "-cRPp", src, dst]
      elsif platform.include?("linux")
        ["cp", "-a", "--reflink=auto", src, dst]
      end
    end

    def spawn_cow_process(cmd)
      pid = Kernel.spawn(*cmd, pgroup: true, in: File::NULL, out: File::NULL, err: File::NULL)
      wait_thread = nil #: Process::Waiter?
      begin
        wait_thread = Process.detach(pid)
      rescue ThreadError
        return [nil, nil]
      ensure
        reap_process_group(pid) if wait_thread.nil?
      end
      [pid, wait_thread]
    rescue SystemCallError
      [nil, nil]
    end

    def terminate_process_group(pid, wait_thread)
      signal_group("TERM", pid)
      if wait_thread.join(COW_KILL_GRACE).nil?
        signal_group("KILL", pid)
        wait_thread.join
      end
    end

    def reap_process_group(pid)
      signal_group("TERM", pid)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + COW_KILL_GRACE
      loop do
        return if Process.waitpid(pid, Process::WNOHANG)

        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        break if remaining <= 0

        sleep([remaining, COW_POLL_INTERVAL].min)
      end
      signal_group("KILL", pid)
      Process.waitpid(pid)
    rescue Errno::ECHILD
      nil
    end

    def signal_group(signal, pid)
      Process.kill(signal, -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def remove_tree(path)
      return unless File.exist?(path) || File.symlink?(path)

      FileUtils.rm_rf(path)
      return unless File.exist?(path) || File.symlink?(path)

      make_directories_writable(path)
      begin
        FileUtils.rm_r(path)
      rescue Errno::ENOENT
        nil
      end
    end

    def make_directories_writable(path)
      stat = File.lstat(path)
      return if stat.symlink? || !stat.directory?

      File.chmod(0o700, path)
      Dir.children(path).each do |entry|
        make_directories_writable(File.join(path, entry))
      end
    rescue Errno::ENOENT
      nil
    end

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
          File.chmod(stat.mode & 0o777, dst_path)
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
