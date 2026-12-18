# frozen_string_literal: true

require "test_helper"
require "socket"
require "tmpdir"
require "fileutils"

class TestWorkspace < Minitest::Test
  def test_copies_project_applying_copy_exclude_and_cleans_up_on_normal_exit
    Dir.mktmpdir do |src|
      create_file(src, "lib/sample.rb", "true\n")
      create_file(src, "exe/tool", "#!/usr/bin/env ruby\n", mode: 0o755)
      create_file(src, ".git/HEAD", "ref: refs/heads/main\n")
      create_file(src, "tmp/cache.txt", "cached\n")
      create_file(src, "vendor/bundle/gem.rb", "gem\n")
      create_file(src, "vendor/keep.rb", "keep\n")
      create_file(src, "custom_ignored/data.txt", "ignore\n")
      create_file(src, "lib/gen_cache/x.rb", "true\n")
      create_file(src, "lib/generator.rb", "true\n")
      File.symlink("sample.rb", File.join(src, "lib/link.rb"))

      workspace_dir = nil
      Rbymtnts::Workspace.open(src, copy_exclude: Rbymtnts::Config::DEFAULT_COPY_EXCLUDE + ["custom_ignored", "lib/gen*/"]) do |ws|
        workspace_dir = ws.dir

        assert File.file?(File.join(ws.dir, "lib/sample.rb"))
        assert File.file?(File.join(ws.dir, "lib/generator.rb"))
        assert File.executable?(File.join(ws.dir, "exe/tool"))
        assert_equal 0o755, File.stat(File.join(ws.dir, "exe/tool")).mode & 0o777
        assert File.symlink?(File.join(ws.dir, "lib/link.rb"))
        assert_equal "sample.rb", File.readlink(File.join(ws.dir, "lib/link.rb"))
        assert File.file?(File.join(ws.dir, "vendor/keep.rb"))

        refute File.exist?(File.join(ws.dir, ".git"))
        refute File.exist?(File.join(ws.dir, "tmp"))
        refute File.exist?(File.join(ws.dir, "vendor/bundle"))
        refute File.exist?(File.join(ws.dir, "custom_ignored"))
        refute File.exist?(File.join(ws.dir, "lib/gen_cache"))
      end

      refute Dir.exist?(workspace_dir), "Workspace directory must be removed after block exits"
    end
  end

  def test_cleans_up_workspace_when_block_raises
    Dir.mktmpdir do |src|
      create_file(src, "lib/sample.rb", "true\n")
      workspace_dir = nil

      assert_raises(RuntimeError) do
        Rbymtnts::Workspace.open(src) do |ws|
          workspace_dir = ws.dir
          assert Dir.exist?(workspace_dir)
          raise "boom"
        end
      end

      refute Dir.exist?(workspace_dir), "Workspace directory must be removed after exception"
    end
  end

  def test_with_mutation_restores_exact_bytes_on_normal_and_exceptional_exit
    Dir.mktmpdir do |src|
      original_bytes = "# 日本語\r\ndef ok\r\n  true\r\nend".b
      mutated_bytes = "# 日本語\r\ndef ok\r\n  false\r\nend".b
      create_file(src, "lib/sample.rb", original_bytes)

      Rbymtnts::Workspace.open(src) do |ws|
        target = File.join(ws.dir, "lib/sample.rb")

        ws.with_mutation("lib/sample.rb", mutated_bytes) do
          assert_equal mutated_bytes, File.binread(target)
          assert_equal original_bytes, File.binread(File.join(src, "lib/sample.rb"))
        end
        assert_equal original_bytes, File.binread(target)

        assert_raises(RuntimeError) do
          ws.with_mutation("lib/sample.rb", mutated_bytes) do
            assert_equal mutated_bytes, File.binread(target)
            raise "test failure"
          end
        end
        assert_equal original_bytes, File.binread(target)
      end
    end
  end

  def test_with_mutation_advances_integer_mtime_on_write_and_restore
    Dir.mktmpdir do |src|
      original_bytes = "a && b\n".b
      mutated_bytes = "a || b\n".b
      create_file(src, "lib/sample.rb", original_bytes)

      Rbymtnts::Workspace.open(src) do |ws|
        target = File.join(ws.dir, "lib/sample.rb")
        cache = {}
        cached_read = lambda do
          stat = File.stat(target)
          key = [stat.size, stat.mtime.to_i]
          cache[key] ||= File.binread(target)
        end

        initial_mtime = File.stat(target).mtime.to_i
        assert_equal original_bytes, cached_read.call

        mutated_mtime1 = nil
        ws.with_mutation("lib/sample.rb", mutated_bytes) do
          mutated_mtime1 = File.stat(target).mtime.to_i
          assert_equal mutated_bytes, cached_read.call
        end
        restored_mtime1 = File.stat(target).mtime.to_i
        assert_equal original_bytes, cached_read.call

        assert_operator mutated_mtime1, :>, initial_mtime
        assert_operator restored_mtime1, :>, mutated_mtime1

        mutated_mtime2 = nil
        assert_raises(RuntimeError) do
          ws.with_mutation("lib/sample.rb", mutated_bytes) do
            mutated_mtime2 = File.stat(target).mtime.to_i
            raise "boom"
          end
        end
        restored_mtime2 = File.stat(target).mtime.to_i

        assert_operator mutated_mtime2, :>, restored_mtime1
        assert_operator restored_mtime2, :>, mutated_mtime2
        assert_equal original_bytes, cached_read.call

        old_sec = Time.now.to_i - 3600
        File.utime(old_sec, old_sec, target)
        ws.with_mutation("lib/sample.rb", mutated_bytes) do
          assert_operator File.stat(target).mtime.to_i, :>=, old_sec + 3500
        end

        future_sec = Time.now.to_i + 60
        File.utime(future_sec, future_sec, target)
        mutated_future = nil
        ws.with_mutation("lib/sample.rb", mutated_bytes) do
          mutated_future = File.stat(target).mtime.to_i
        end
        restored_future = File.stat(target).mtime.to_i

        assert_operator mutated_future, :>, future_sec
        assert_operator restored_future, :>, mutated_future
      end
    end
  end

  def test_with_mutation_handles_readonly_file_and_rejects_escape
    Dir.mktmpdir do |src|
      create_file(src, "lib/readonly.rb", "true\n", mode: 0o444)

      Rbymtnts::Workspace.open(src) do |ws|
        target = File.join(ws.dir, "lib/readonly.rb")

        ws.with_mutation("lib/readonly.rb", "false\n".b) do
          assert_equal "false\n".b, File.binread(target)
        end

        assert_equal "true\n".b, File.binread(target)
        assert_equal 0o444, File.stat(target).mode & 0o777

        assert_raises(Rbymtnts::ExecutionError) do
          ws.with_mutation("../escape.rb", "false\n".b) {}
        end
      end
    end
  end

  def test_with_mutation_refuses_symlinks_and_outside_realpath
    Dir.mktmpdir do |parent|
      src = File.join(parent, "project")
      outside_dir = File.join(parent, "outside_dir")
      FileUtils.mkdir_p(outside_dir)
      outside_file = File.join(outside_dir, "secret.rb")
      File.write(outside_file, "true\n")

      create_file(src, "lib/real.rb", "true\n")
      File.symlink("real.rb", File.join(src, "lib/internal_link.rb"))
      File.symlink(outside_file, File.join(src, "lib/abs_link.rb"))
      File.symlink(outside_dir, File.join(src, "lib/ext_dir"))

      Rbymtnts::Workspace.open(src) do |ws|
        err_internal = assert_raises(Rbymtnts::ExecutionError) do
          ws.with_mutation("lib/internal_link.rb", "false\n".b) {}
        end
        assert_match(/Refusing to mutate symlink target/, err_internal.message)

        assert_raises(Rbymtnts::ExecutionError) do
          ws.with_mutation("lib/abs_link.rb", "false\n".b) {}
        end
        assert_raises(Rbymtnts::ExecutionError) do
          ws.with_mutation("lib/ext_dir/secret.rb", "false\n".b) {}
        end
      end

      assert_equal "true\n", File.read(outside_file)
    end
  end

  def test_copy_tree_applies_dotmatch_copy_exclude_and_skips_special_files
    Dir.mktmpdir do |src|
      create_file(src, "lib/keep.rb", "true\n")
      create_file(src, "lib/.secret.rb", "true\n")
      sock_path = File.join(src, "lib/named.sock")
      server = UNIXServer.new(sock_path)
      begin
        Rbymtnts::Workspace.open(src, copy_exclude: ["lib/*.rb"]) do |ws|
          refute File.exist?(File.join(ws.dir, "lib/keep.rb"))
          refute File.exist?(File.join(ws.dir, "lib/.secret.rb")), "copy_exclude must match dotfiles via dotmatch: true"
          refute File.exist?(File.join(ws.dir, "lib/named.sock")), "Non-regular special files (socket) must be skipped"
        end
      ensure
        server.close
      end
    end
  end

  def test_workspace_normalizes_trailing_slash_dir_and_cleans_up_on_interrupt_during_populate
    Dir.mktmpdir do |parent|
      src = File.join(parent, "project")
      ws_dir = File.join(parent, "ws")
      FileUtils.mkdir_p(ws_dir)
      create_file(src, "lib/a.rb", "true\n")

      ws = Rbymtnts::Workspace.new(source_root: src, dir: "#{ws_dir}/").populate
      ws.with_mutation("lib/a.rb", "false\n".b) do
        assert_equal "false\n", File.read(File.join(ws_dir, "lib/a.rb"))
      end
      assert_equal "true\n", File.read(File.join(ws_dir, "lib/a.rb"))

      # Verify non-StandardError (Interrupt) during populate cleans up temp workspace (both block and non-block forms)
      created_dir = nil
      original_new = Rbymtnts::Workspace.method(:new)
      Rbymtnts::Workspace.define_singleton_method(:new) do |**kwargs|
        instance = original_new.call(**kwargs)
        created_dir = instance.dir
        instance.define_singleton_method(:populate) { raise Interrupt, "ctrl-c" }
        instance
      end
      begin
        assert_raises(Interrupt) { Rbymtnts::Workspace.open(src) {} }
        refute_nil created_dir
        refute Dir.exist?(created_dir), "Temp workspace must be removed on Interrupt during populate (block form)"

        created_dir = nil
        assert_raises(Interrupt) { Rbymtnts::Workspace.open(src) }
        refute_nil created_dir
        refute Dir.exist?(created_dir), "Temp workspace must be removed on Interrupt during populate (non-block form)"
      ensure
        Rbymtnts::Workspace.singleton_class.send(:remove_method, :new)
      end
    end
  end

  def test_copy_tree_skips_workspace_itself_when_tmpdir_is_inside_source_root
    Dir.mktmpdir do |src|
      create_file(src, "lib/a.rb", "true\n")
      nested_tmp = File.join(src, ".cache/tmp")
      FileUtils.mkdir_p(nested_tmp)
      ws_dir = File.join(nested_tmp, "rbymtnts-self")
      Dir.mkdir(ws_dir)

      ws = Rbymtnts::Workspace.new(source_root: src, dir: ws_dir).populate
      assert File.file?(File.join(ws.dir, "lib/a.rb"))
      refute Dir.exist?(File.join(ws.dir, ".cache/tmp/rbymtnts-self"))
    end
  end

  def test_open_without_block_allows_manual_idempotent_cleanup
    Dir.mktmpdir do |src|
      create_file(src, "lib/sample.rb", "true\n")
      ws = Rbymtnts::Workspace.open(src)
      begin
        assert Dir.exist?(ws.dir)
        assert File.file?(File.join(ws.dir, "lib/sample.rb"))
      ensure
        ws.cleanup
      end

      refute Dir.exist?(ws.dir)
      ws.cleanup

      pre_removed = Rbymtnts::Workspace.open(src)
      FileUtils.rm_rf(pre_removed.dir)
      pre_removed.cleanup
      refute Dir.exist?(pre_removed.dir)
    end
  end

  def test_open_aborts_copy_and_cleans_up_when_check_cancelled_raises
    Dir.mktmpdir do |src|
      create_file(src, "lib/a.rb", "true\n")
      create_file(src, "lib/b.rb", "false\n")

      Dir.mktmpdir do |tmp_root|
        previous_tmpdir = ENV["TMPDIR"]
        ENV["TMPDIR"] = tmp_root
        begin
          calls = 0
          assert_raises(Rbymtnts::InterruptedError) do
            Rbymtnts::Workspace.open(src, check_cancelled: -> {
              calls += 1
              raise Rbymtnts::InterruptedError.new("TERM") if calls >= 2
            }) {}
          end

          assert_equal [], Dir.children(tmp_root)
        ensure
          ENV["TMPDIR"] = previous_tmpdir
        end
      end
    end
  end

  private

  def create_file(root, rel_path, content, mode: nil)
    full = File.join(root, rel_path)
    FileUtils.mkdir_p(File.dirname(full))
    File.binwrite(full, content)
    File.chmod(mode, full) if mode
  end
end
