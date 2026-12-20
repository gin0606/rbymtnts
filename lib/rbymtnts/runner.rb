# frozen_string_literal: true

require "digest"

module Rbymtnts
  class Runner
    AUTO_TIMEOUT_MULTIPLIER = 5.0
    MIN_AUTO_TIMEOUT = 30.0
    SIGNAL_BYTES = {"INT" => "I", "TERM" => "T"}.freeze

    class CloneAborted < StandardError
    end
    private_constant :CloneAborted

    def initialize(config:, root: Dir.pwd, generator: nil, command_runner: CommandRunner.new, progress: nil, jsonl: nil)
      @config = config
      @root = File.expand_path(root)
      @generator = generator || Generator.for_mutators(
        config.generator_mutators,
        rails_controller_superclasses: config.rails_controller_superclasses
      )
      @command_runner = command_runner
      @progress = progress
      @jsonl = jsonl
      @signal_mutex = Mutex.new
      @interrupted_signal = nil #: String?
      @pending_signal = nil #: String?
    end

    def list
      _sources, mutations, ignored_count, unmatched_id_count, ignored_mutations = discover_mutations
      ListResult.new(
        mutations: mutations,
        ignored_count: ignored_count,
        unmatched_id_count: unmatched_id_count,
        ignored_mutations: ignored_mutations
      )
    end

    def run
      test_command = @config.test_command
      raise ConfigError, "test_command is required" if test_command.nil?

      with_signal_handling do |begin_summary|
        with_jsonl_writer do |jsonl|
          sources, mutations, ignored_count, unmatched_id_count, ignored_mutations = discover_mutations
          yield unmatched_id_count if block_given?
          check_cancelled!
          file_digests = build_file_digests(sources)
          jsonl&.write_header(file_digests: file_digests)

          run_result = if mutations.empty?
            RunResult.new(
              results: [],
              ignored_count: ignored_count,
              baseline_duration: nil,
              timeout: @config.timeout,
              file_digests: file_digests,
              unmatched_id_count: unmatched_id_count,
              ignored_mutations: ignored_mutations
            )
          else
            run_with_workspaces(
              test_command,
              sources,
              mutations,
              ignored_count,
              file_digests,
              unmatched_id_count,
              ignored_mutations,
              jsonl
            )
          end

          if jsonl
            begin_summary.call
            jsonl.write_summary(run_result)
          else
            check_cancelled!
          end
          run_result
        end
      end
    end

    private

    def with_jsonl_writer
      return yield(@jsonl) if @jsonl

      output_jsonl = @config.output_jsonl
      return yield(nil) if output_jsonl.nil?

      Reporter::Jsonl.open(File.expand_path(output_jsonl, @root)) do |writer|
        yield(writer)
      end
    end

    def run_with_workspaces(test_command, sources, mutations, ignored_count, file_digests, unmatched_id_count, ignored_mutations, jsonl)
      worker_count = [@config.jobs, mutations.size].min
      workspaces = [] #: Array[Workspace]
      begin
        workspaces = prepare_workspaces(worker_count)

        @progress&.baseline_started
        baseline_duration = run_baselines(test_command, workspaces)
        check_cancelled!

        effective_timeout = compute_timeout(baseline_duration)
        @progress&.baseline_finished(
          duration: baseline_duration,
          timeout: effective_timeout,
          total_mutations: mutations.size,
          workers: worker_count
        )

        results = execute_mutations(mutations, sources, test_command, workspaces, effective_timeout, jsonl)
        check_cancelled!

        RunResult.new(
          results: results,
          ignored_count: ignored_count,
          baseline_duration: baseline_duration,
          timeout: effective_timeout,
          file_digests: file_digests,
          unmatched_id_count: unmatched_id_count,
          ignored_mutations: ignored_mutations
        )
      ensure
        cleanup_workspaces(workspaces)
      end
    end

    def discover_mutations
      target_ranges = nil #: Hash[String, :all | Array[Range[Integer]]]?
      load_target_ranges = -> do
        target_ranges ||= FileFinder.new(
          root: @root,
          paths: @config.paths,
          exclude: @config.exclude,
          copy_exclude: @config.copy_exclude
        ).find_with_ranges
      end

      diff = collect_git_diff(target_paths: -> { load_target_ranges.call.keys })
      resolved_target_ranges = load_target_ranges.call
      resolved_target_ranges = resolved_target_ranges.select { |rel_path, _| diff.include_file?(rel_path) } if diff

      sources = {} #: Hash[String, String]
      mutations = [] #: Array[Mutation]
      ignored_count = 0
      ignored_mutations = @config.show_ignored? ? [] : nil #: Array[IgnoredMutation]?

      resolved_target_ranges.each do |rel_path, path_ranges|
        check_cancelled!
        source_bytes = File.binread(File.join(@root, rel_path))
        sources[rel_path] = source_bytes
        directives = CommentDirectives.parse(source_bytes, file_path: rel_path)
        effective_ranges = if diff && (diff_ranges = diff.ranges_for(rel_path))
          FileFinder.intersect_ranges(path_ranges, diff_ranges)
        else
          path_ranges
        end
        line_ranges = effective_ranges.is_a?(Array) ? effective_ranges : nil

        if ignored_mutations
          active, file_ignored_mutations = @generator.generate_with_ignored(rel_path, source_bytes, line_ranges: line_ranges) do |mutation|
            @config.ignore_match(mutation) || directives.ignore_match(mutation)
          end
          mutations.concat(active)
          ignored_mutations.concat(file_ignored_mutations)
          ignored_count += file_ignored_mutations.size
        else
          active, file_ignored = @generator.generate_filtered(rel_path, source_bytes, line_ranges: line_ranges) do |mutation|
            @config.ignored?(mutation) || directives.ignored?(mutation)
          end
          mutations.concat(active)
          ignored_count += file_ignored
        end
      end

      mutations, unmatched_id_count = filter_by_only_ids(mutations)
      [sources, mutations, ignored_count, unmatched_id_count, ignored_mutations]
    end

    def filter_by_only_ids(mutations)
      only_ids = @config.only_ids
      return [mutations, 0] if only_ids.nil?

      requested = only_ids.to_set
      filtered = mutations.select { |mutation| requested.include?(mutation.id) }
      matched = filtered.map(&:id).to_set
      [filtered, (requested - matched).size]
    end

    def collect_git_diff(target_paths: nil)
      return nil unless @config.diff_mode?

      GitDiff.new(root: @root).collect(base: @config.base, uncommitted: @config.uncommitted?, target_paths: target_paths)
    end

    def build_file_digests(sources)
      sources.transform_values { |source_bytes| Digest::SHA256.hexdigest(source_bytes) }
    end

    def run_baselines(test_command, workspaces)
      if workspaces.size == 1
        return run_baseline(test_command, workspaces[0], worker_number: 1, multi_worker: false).duration
      end

      durations = Array.new(workspaces.size) #: Array[Float?]
      worker_error = nil #: Exception?
      interrupted_error = nil #: InterruptedError?
      aborted = false
      state_mutex = Mutex.new
      threads = [] #: Array[Thread]
      joined = false # rbymtnts:disable boolean -- abort cleanup guard when worker raises non-StandardError or main thread aborts

      begin
        workspaces.each_with_index do |workspace, idx|
          thread = Thread.new do
            handled = false
            begin
              result = run_baseline(test_command, workspace, worker_number: idx + 1, multi_worker: true)
              state_mutex.synchronize { durations[idx] = result.duration }
              handled = true
            rescue InterruptedError => e
              state_mutex.synchronize { interrupted_error ||= e }
              handled = true # rbymtnts:disable boolean -- concurrent non-StandardError worker abort coordination
            rescue StandardError, ScriptError => e
              first_error = state_mutex.synchronize do
                if worker_error.nil? # rbymtnts:disable conditional -- dedup concurrent worker errors
                  worker_error = e
                  true
                else
                  false # rbymtnts:disable boolean -- dedup concurrent worker errors
                end
              end
              cancel_command_runner(signal_name: "TERM", force: false) if first_error # rbymtnts:disable conditional, boolean, string_literal -- dedup concurrent cancellation; graceful TERM before KILL; signal_name is internal while worker_error takes precedence
              handled = true # rbymtnts:disable boolean -- concurrent non-StandardError worker abort coordination
            ensure
              unless handled
                first_abort = state_mutex.synchronize do
                  if !aborted && worker_error.nil? # rbymtnts:disable conditional, logical -- true/|| branch dedups concurrent worker aborts
                    aborted = true # rbymtnts:disable boolean -- dedup concurrent worker aborts
                    true
                  else
                    false # rbymtnts:disable boolean -- dedup concurrent worker aborts
                  end
                end
                cancel_command_runner(signal_name: "TERM", force: false) if first_abort # rbymtnts:disable conditional, boolean, string_literal -- true branch dedups concurrent cancellation; graceful TERM before KILL; signal_name is internal during abort
              end
            end
          end
          thread.report_on_exception = false # rbymtnts:disable boolean -- stderr hygiene only
          threads << thread
        end

        threads.each(&:join)
        joined = true
      ensure
        cleanup_aborted_threads(threads) unless joined # rbymtnts:disable conditional -- abort cleanup guard when worker raises non-StandardError or main thread aborts
      end

      check_cancelled!
      raise worker_error if worker_error
      raise interrupted_error if interrupted_error

      durations.compact.max || 0.0
    end

    def run_baseline(test_command, workspace, worker_number:, multi_worker:)
      result = @command_runner.run(
        test_command,
        chdir: workspace.dir,
        timeout: @config.timeout,
        env: worker_env(worker_number)
      )
      return result if result.success?

      reason = if result.timed_out?
        "timed out after #{@config.timeout}s"
      elsif result.termsig
        "terminated by signal #{result.termsig}"
      else
        "exited with status #{result.exit_status.inspect}"
      end

      details = [result.stderr.strip, result.stdout.strip].reject(&:empty?).join("\n")
      worker_suffix = multi_worker ? " on worker #{worker_number}" : ""
      message = "Baseline test command failed#{worker_suffix} (#{reason}): #{test_command}"
      message = "#{message}\n#{details}" unless details.empty?
      raise BaselineError, message
    end

    def compute_timeout(baseline_duration)
      @config.timeout || [baseline_duration * AUTO_TIMEOUT_MULTIPLIER, MIN_AUTO_TIMEOUT].max
    end

    def open_workspace(source_root, copy_exclude:)
      Workspace.open(source_root, copy_exclude: copy_exclude, check_cancelled: -> { check_cancelled! })
    end

    def clone_workspace(source_root)
      Workspace.clone_from(source_root, check_cancelled: -> { check_cancelled! })
    end

    def prepare_workspaces(worker_count)
      workspaces = [] #: Array[Workspace]
      succeeded = false

      begin
        first = open_workspace(@root, copy_exclude: @config.copy_exclude)
        workspaces << first

        if worker_count > 1
          check_cancelled!
          workspaces.concat(clone_workspaces(first.dir, worker_count - 1))
        end

        succeeded = true
        workspaces
      ensure
        cleanup_workspaces(workspaces) unless succeeded
      end
    end

    def clone_workspaces(source_dir, count)
      return [clone_workspace(source_dir)] if count == 1

      created = Array.new(count) #: Array[Workspace?]
      worker_error = nil #: Exception?
      interrupted_error = nil #: InterruptedError?
      aborted = false
      state_mutex = Mutex.new
      threads = [] #: Array[Thread]
      joined = false
      succeeded = false

      clone_check_cancelled = lambda do
        check_cancelled!
        raise CloneAborted if state_mutex.synchronize { aborted }
      end

      begin
        count.times do |idx|
          thread = Thread.new do
            handled = false
            begin
              ws = Workspace.clone_from(source_dir, check_cancelled: clone_check_cancelled)
              state_mutex.synchronize { created[idx] = ws }
              handled = true
            rescue CloneAborted
              handled = true
            rescue InterruptedError => e
              state_mutex.synchronize do
                interrupted_error ||= e
                aborted = true
              end
              handled = true
            rescue StandardError, ScriptError => e
              state_mutex.synchronize do
                worker_error ||= e
                aborted = true
              end
              handled = true
            ensure
              state_mutex.synchronize { aborted = true } unless handled
            end
          end
          thread.report_on_exception = false # rbymtnts:disable boolean -- stderr hygiene only
          threads << thread
        end

        threads.each(&:join)
        joined = true

        check_cancelled!
        raise worker_error if worker_error
        raise interrupted_error if interrupted_error

        result = created.map { |ws| ws || raise(ExecutionError, "Missing cloned workspace") } # rbymtnts:disable method_call, string_literal -- Steep narrowing from Array[Workspace?] after all clone threads complete
        succeeded = true
        result
      ensure
        unless joined
          state_mutex.synchronize { aborted = true }
          threads.each do |thread|
            sleep(CommandRunner::POLL_INTERVAL) while thread.alive?
          end
        end
        cleanup_workspaces(created.compact) unless succeeded
      end
    end

    def cleanup_workspaces(workspaces)
      return if workspaces.empty?

      if workspaces.size == 1
        workspaces[0].cleanup
        return
      end

      first_error = nil #: Exception?
      state_mutex = Mutex.new
      threads = [] #: Array[Thread]
      started_count = 0
      joined = false

      begin
        workspaces.each do |workspace|
          thread = Thread.new(workspace) do |ws|
            ws.cleanup
          rescue StandardError, ScriptError => e
            state_mutex.synchronize { first_error ||= e }
          end
          started_count += 1
          thread.report_on_exception = false # rbymtnts:disable boolean -- stderr hygiene only
          threads << thread
        rescue ThreadError
          started_count += 1
          begin
            workspace.cleanup
          rescue StandardError, ScriptError => e
            state_mutex.synchronize { first_error ||= e }
          end
        end

        threads.each(&:join)
        joined = true
      ensure
        unless joined
          threads.each do |thread|
            sleep(CommandRunner::POLL_INTERVAL) while thread.alive?
          end
          unstarted = workspaces[started_count..] || []
          cleanup_remaining_sequentially(unstarted, 0)
        end
      end

      raise first_error if first_error
    end

    def cleanup_remaining_sequentially(workspaces, index)
      return if index >= workspaces.size

      begin
        workspaces[index].cleanup
      rescue StandardError, ScriptError
        nil
      ensure
        cleanup_remaining_sequentially(workspaces, index + 1)
      end
    end

    def worker_env(worker_number)
      env = {"RBYMTNTS_WORKER" => worker_number.to_s}
      if @config.jobs > 1
        env["TEST_ENV_NUMBER"] = (worker_number == 1) ? "" : worker_number.to_s
      end
      env
    end

    def execute_mutations(mutations, sources, test_command, workspaces, timeout, jsonl = nil)
      if workspaces.size == 1 # rbymtnts:disable conditional, numeric_literal -- false branch equivalent: single-worker fast path matches execute_parallel
        execute_sequential(mutations, sources, test_command, workspaces[0], timeout, jsonl)
      else
        execute_parallel(mutations, sources, test_command, workspaces, timeout, jsonl)
      end
    end

    def execute_sequential(mutations, sources, test_command, workspace, timeout, jsonl = nil)
      env = worker_env(1)
      total = mutations.size
      mutations.each_with_index.map do |mutation, index|
        check_cancelled!
        result = run_mutation(mutation, sources.fetch(mutation.file_path), test_command, workspace, timeout, env)
        jsonl&.write_mutation(result)
        @progress&.mutation_finished(completed: index + 1, total: total, result: result)
        result
      end
    end

    def execute_parallel(mutations, sources, test_command, workspaces, timeout, jsonl = nil)
      queue = Thread::Queue.new #: Thread::Queue[[Integer, Mutation]]
      mutations.each_with_index { |mutation, index| queue << [index, mutation] }
      queue.close

      total = mutations.size
      results = Array.new(total) #: Array[MutationResult?]
      completed = 0
      worker_error = nil #: Exception?
      interrupted_error = nil #: InterruptedError?
      aborted = false
      state_mutex = Mutex.new
      threads = [] #: Array[Thread]
      joined = false # rbymtnts:disable boolean -- abort cleanup guard when worker raises non-StandardError or main thread aborts

      begin
        workspaces.each_with_index do |workspace, idx|
          env = worker_env(idx + 1)
          thread = Thread.new do
            handled = false
            begin
              while (item = queue.pop)
                break if cancelled? || state_mutex.synchronize { aborted || !worker_error.nil? || !interrupted_error.nil? } # rbymtnts:disable conditional, logical -- concurrent early-stop race check (queue.clear also drains)

                index, mutation = item
                result = run_mutation(mutation, sources.fetch(mutation.file_path), test_command, workspace, timeout, env)
                jsonl&.write_mutation(result)
                state_mutex.synchronize do
                  results[index] = result
                  completed += 1
                  @progress&.mutation_finished(completed: completed, total: total, result: result)
                end
              end
              handled = true
            rescue InterruptedError => e
              state_mutex.synchronize { interrupted_error ||= e }
              handled = true # rbymtnts:disable boolean -- concurrent non-StandardError worker abort coordination
            rescue StandardError, ScriptError => e
              first_error = state_mutex.synchronize do
                if worker_error.nil? # rbymtnts:disable conditional -- dedup concurrent worker errors
                  worker_error = e
                  true
                else
                  false # rbymtnts:disable boolean -- dedup concurrent worker errors
                end
              end
              if first_error # rbymtnts:disable conditional -- dedup concurrent worker errors
                queue.clear
                cancel_command_runner(signal_name: "TERM", force: false) # rbymtnts:disable boolean, string_literal -- graceful TERM before KILL; signal_name is internal while worker_error takes precedence
              end
              handled = true # rbymtnts:disable boolean -- concurrent non-StandardError worker abort coordination
            ensure
              unless handled
                first_abort = state_mutex.synchronize do
                  if !aborted && worker_error.nil? # rbymtnts:disable conditional, logical -- true/|| branch dedups concurrent worker aborts
                    aborted = true # rbymtnts:disable boolean -- dedup concurrent worker aborts
                    true
                  else
                    false # rbymtnts:disable boolean -- dedup concurrent worker aborts
                  end
                end
                if first_abort # rbymtnts:disable conditional -- true branch dedups concurrent worker aborts
                  queue.clear
                  cancel_command_runner(signal_name: "TERM", force: false) # rbymtnts:disable boolean, string_literal -- graceful TERM before KILL; signal_name is internal during abort
                end
              end
            end
          end
          thread.report_on_exception = false # rbymtnts:disable boolean -- stderr hygiene only
          threads << thread
        end

        threads.each(&:join)
        joined = true # rbymtnts:disable boolean -- abort cleanup guard when worker raises non-StandardError or main thread aborts
      ensure
        cleanup_aborted_threads(threads, queue: queue) unless joined # rbymtnts:disable conditional -- abort cleanup guard when worker raises non-StandardError or main thread aborts
      end

      check_cancelled!
      raise worker_error if worker_error
      raise interrupted_error if interrupted_error

      results.map { |result| result || raise(ExecutionError, "Missing mutation result") } # rbymtnts:disable method_call, string_literal -- Steep narrowing from Array[MutationResult?] after all workers complete
    end

    def cleanup_aborted_threads(threads, queue: nil)
      queue&.clear
      cancel_command_runner(signal_name: "TERM", force: false)
      threads.each do |thread|
        sleep(CommandRunner::POLL_INTERVAL) while thread.alive?
      end
    end

    def run_mutation(mutation, source_bytes, test_command, workspace, timeout, env)
      mutated_bytes = mutation.apply(source_bytes)
      cmd_result = workspace.with_mutation(mutation.file_path, mutated_bytes) do
        @command_runner.run(test_command, chdir: workspace.dir, timeout: timeout, env: env)
      end

      stdout_excerpt = @config.include_output? ? cmd_result.stdout : nil
      stderr_excerpt = @config.include_output? ? cmd_result.stderr : nil

      MutationResult.new(
        mutation: mutation,
        status: classify(cmd_result),
        duration: cmd_result.duration,
        exit_status: cmd_result.exit_status,
        termsig: cmd_result.termsig,
        stdout_excerpt: stdout_excerpt,
        stderr_excerpt: stderr_excerpt
      )
    end

    def with_signal_handling
      reset_signal_state
      reset_command_runner_cancellation

      read_io, write_io = IO.pipe
      monitor = nil #: Thread?
      previous_handlers = {} #: Hash[String, untyped]
      begin
        monitor = start_signal_monitor(read_io)
        committing_summary = false
        SIGNAL_BYTES.each do |sig_name, byte|
          prev = Signal.trap(sig_name) do
            next if committing_summary

            @pending_signal ||= sig_name
            write_io.write_nonblock(byte)
          rescue IO::WaitWritable, IOError, Errno::EPIPE
            nil
          end
          case prev
          when "IGNORE", nil
            Signal.trap(sig_name, prev)
          else
            previous_handlers[sig_name] = prev
          end
        end

        begin_summary = -> {
          # Stop accepting signals before checking for one already received.
          committing_summary = true
          check_cancelled!
        }
        begin
          yield(begin_summary)
        rescue => e
          check_cancelled! unless committing_summary
          raise e
        end
      ensure
        begin
          previous_handlers.each do |sig_name, handler|
            Signal.trap(sig_name, handler)
          end
        ensure
          begin
            write_io.close unless write_io.closed? # rbymtnts:disable conditional -- false branch equivalent (double-close guard; true branch deadlocks monitor.join)
            begin
              monitor&.join # rbymtnts:disable safe_navigation -- Steep/ThreadError nil-monitor guard
            rescue
              nil
            end
          ensure
            read_io.close unless read_io.closed? # rbymtnts:disable conditional -- false branch equivalent (double-close guard)
            reset_signal_state
            reset_command_runner_cancellation
          end
        end
      end
    end

    def start_signal_monitor(read_io)
      thread = Thread.new do
        cancel_thread = nil #: Thread?
        first = true
        while (byte = read_io.getc)
          sig = (byte == "T") ? "TERM" : "INT"
          if first
            first = false
            @signal_mutex.synchronize { @interrupted_signal ||= sig }
            cancel_thread = begin
              t = Thread.new { cancel_command_runner(signal_name: sig, force: false) }
              t.report_on_exception = false # rbymtnts:disable boolean -- stderr hygiene only
              t
            rescue ThreadError
              cancel_command_runner(signal_name: sig, force: false) # rbymtnts:disable boolean -- ThreadError fallback
              nil
            end
            notify_interrupted(sig)
          else
            cancel_command_runner(signal_name: sig, force: true)
          end
        end
      ensure
        begin
          cancel_thread&.join # rbymtnts:disable safe_navigation -- rescue catches NoMethodError when nil
        rescue
          nil
        end
      end
      thread.report_on_exception = false # rbymtnts:disable boolean -- stderr hygiene only
      thread
    end

    def notify_interrupted(sig)
      @progress&.interrupted(sig)
    rescue IOError, SystemCallError
      nil
    end

    def reset_signal_state
      @pending_signal = nil
      @signal_mutex.synchronize { @interrupted_signal = nil }
    end

    # rbymtnts:disable-next-line method_body -- dual-path signal-trap / monitor-thread race check
    def cancelled?
      !@pending_signal.nil? || @signal_mutex.synchronize { !@interrupted_signal.nil? } # rbymtnts:disable logical -- dual-path signal-trap / monitor-thread race check
    end

    def check_cancelled!
      sig = @signal_mutex.synchronize { @interrupted_signal } || @pending_signal # rbymtnts:disable logical -- dual-path signal-trap / monitor-thread race check
      raise InterruptedError.new(sig) if sig
    end

    def cancel_command_runner(signal_name:, force:)
      case (runner = @command_runner)
      when CommandRunner
        runner.cancel(signal_name: signal_name, force: force)
      end
    end

    def reset_command_runner_cancellation
      case (runner = @command_runner)
      when CommandRunner
        runner.reset_cancellation
      end
    end

    def classify(cmd_result)
      if cmd_result.timed_out?
        :timeout
      elsif cmd_result.success?
        :survived
      else
        :killed
      end
    end
  end
end
