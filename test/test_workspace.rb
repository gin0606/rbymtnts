# frozen_string_literal: true

require "test_helper"
require "socket"
require "tmpdir"
require "fileutils"

class TestWorkspace < Minitest::Test
  include ProcessTestHelper

  def test_copies_project_applying_copy_exclude_and_cleans_up_on_normal_exit
    Dir.mktmpdir do |src|
      create_file(src, "lib/sample.rb", "true\n")
      create_file(src, "exe/tool", "#!/usr/bin/env ruby\n", mode: 0o755)
      create_file(src, ".git/HEAD", "ref: refs/heads/main\n")
      create_file(src, ".bundle/config", "---\nBUNDLE_PATH: \"vendor/bundle\"\n")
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
        refute File.exist?(File.join(ws.dir, ".bundle"))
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

  def test_clone_from_copies_readonly_tree_without_hardlinks_and_cleans_up
    Dir.mktmpdir do |parent|
      src = File.join(parent, "project")
      outside = File.join(parent, "outside")
      tmp_root = File.join(parent, "tmp")
      FileUtils.mkdir_p([src, outside, tmp_root])
      File.write(File.join(outside, "secret.rb"), "secret\n")

      create_file(src, "lib/sample.rb", "true\n")
      create_file(src, "lib/.dot.rb", "dot\n")
      create_file(src, "exe/tool", "#!/usr/bin/env ruby\n", mode: 0o755)
      create_file(src, "ro_dir/sub_ro/readonly.rb", "true\n", mode: 0o444)
      File.symlink("sample.rb", File.join(src, "lib/rel_link.rb"))
      File.symlink("missing.rb", File.join(src, "lib/broken_link.rb"))
      File.symlink(outside, File.join(src, "lib/ext_dir"))
      File.symlink(outside, File.join(src, "ro_dir/ext_dir"))
      sock_path = File.join(src, "lib/named.sock")
      server = UNIXServer.new(sock_path)

      File.chmod(0o555, File.join(src, "ro_dir/sub_ro"))
      File.chmod(0o555, File.join(src, "ro_dir"))
      File.chmod(0o555, outside)

      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        Rbymtnts::Workspace.open(src) do |ws0|
          clone_dir = nil
          Rbymtnts::Workspace.clone_from(ws0.dir) do |ws1|
            clone_dir = ws1.dir
            assert File.file?(File.join(ws1.dir, "lib/sample.rb"))
            assert File.file?(File.join(ws1.dir, "lib/.dot.rb"))
            assert_equal 0o755, File.stat(File.join(ws1.dir, "exe/tool")).mode & 0o777
            assert_equal 0o555, File.stat(File.join(ws1.dir, "ro_dir")).mode & 0o777
            assert_equal 0o555, File.stat(File.join(ws1.dir, "ro_dir/sub_ro")).mode & 0o777
            assert_equal 0o444, File.stat(File.join(ws1.dir, "ro_dir/sub_ro/readonly.rb")).mode & 0o777
            assert_equal "sample.rb", File.readlink(File.join(ws1.dir, "lib/rel_link.rb"))
            assert_equal "missing.rb", File.readlink(File.join(ws1.dir, "lib/broken_link.rb"))
            assert_equal outside, File.readlink(File.join(ws1.dir, "lib/ext_dir"))
            assert_equal outside, File.readlink(File.join(ws1.dir, "ro_dir/ext_dir"))
            refute File.exist?(File.join(ws1.dir, "lib/named.sock"))
            refute_equal File.stat(File.join(ws0.dir, "lib/sample.rb")).ino, File.stat(File.join(ws1.dir, "lib/sample.rb")).ino

            ws1.with_mutation("ro_dir/sub_ro/readonly.rb", "false\n".b) do
              assert_equal "false\n".b, File.binread(File.join(ws1.dir, "ro_dir/sub_ro/readonly.rb"))
              assert_equal "true\n".b, File.binread(File.join(ws0.dir, "ro_dir/sub_ro/readonly.rb"))
              assert_equal "true\n".b, File.binread(File.join(src, "ro_dir/sub_ro/readonly.rb"))
            end
            assert_equal "true\n".b, File.binread(File.join(ws1.dir, "ro_dir/sub_ro/readonly.rb"))
            assert_equal 0o444, File.stat(File.join(ws1.dir, "ro_dir/sub_ro/readonly.rb")).mode & 0o777

            assert_raises(Rbymtnts::ExecutionError) { ws1.with_mutation("../escape.rb", "false\n".b) {} }
            assert_raises(Rbymtnts::ExecutionError) { ws1.with_mutation("lib/ext_dir/secret.rb", "false\n".b) {} }
          end
          refute Dir.exist?(clone_dir)

          manual = Rbymtnts::Workspace.clone_from(ws0.dir)
          begin
            assert File.file?(File.join(manual.dir, "ro_dir/sub_ro/readonly.rb"))
          ensure
            manual.cleanup
          end
          refute Dir.exist?(manual.dir)

          # Verify CoW cp is actually invoked with platform flags and succeeds without copy_tree fallback
          if RUBY_PLATFORM.include?("darwin") || RUBY_PLATFORM.include?("linux")
            wrap_bin = File.join(parent, "wrap_bin")
            args_file = File.join(parent, "cp_args.txt")
            FileUtils.mkdir_p(wrap_bin)
            real_cp = ENV["PATH"].split(File::PATH_SEPARATOR).map { |p| File.join(p, "cp") }.find { |p| File.executable?(p) }
            refute_nil real_cp
            wrap_cp = File.join(wrap_bin, "cp")
            File.write(wrap_cp, <<~SH)
              #!/bin/sh
              printf '%s\n' "$@" > #{args_file.inspect}
              exec #{real_cp.inspect} "$@"
            SH
            File.chmod(0o755, wrap_cp)

            previous_path = ENV["PATH"]
            ENV["PATH"] = "#{wrap_bin}:#{previous_path}"
            original_new = Rbymtnts::Workspace.method(:new)
            Rbymtnts::Workspace.define_singleton_method(:new) do |**kwargs|
              ws = original_new.call(**kwargs)
              ws.define_singleton_method(:populate) { |**_kw| raise "CoW clone must not fall back to copy_tree" }
              ws
            end
            begin
              Rbymtnts::Workspace.clone_from(ws0.dir) do |ws2|
                assert File.file?(File.join(ws2.dir, "lib/sample.rb"))
                recorded_args = File.readlines(args_file, chomp: true)
                expected_flags = RUBY_PLATFORM.include?("darwin") ? ["-cRPp"] : ["-a", "--reflink=auto"]
                assert_equal expected_flags + [File.realpath(ws0.dir), ws2.dir], recorded_args
              end
            ensure
              Rbymtnts::Workspace.singleton_class.send(:remove_method, :new)
              ENV["PATH"] = previous_path
            end
          end
        end

        assert_equal [], Dir.children(tmp_root)
        assert_equal "secret\n", File.read(File.join(outside, "secret.rb"))
        assert_equal 0o555, File.stat(outside).mode & 0o777
      ensure
        ENV["TMPDIR"] = previous_tmpdir
        server.close
        File.chmod(0o755, outside)
        File.chmod(0o755, File.join(src, "ro_dir"))
        File.chmod(0o755, File.join(src, "ro_dir/sub_ro"))
        File.chmod(0o644, File.join(src, "ro_dir/sub_ro/readonly.rb"))
      end
    end
  end

  def test_clone_from_falls_back_to_copy_tree_when_cow_fails_or_is_unavailable
    Dir.mktmpdir do |parent|
      src = File.join(parent, "project")
      tmp_root = File.join(parent, "tmp")
      fake_bin = File.join(parent, "fake_bin")
      empty_bin = File.join(parent, "empty_bin")
      marker = File.join(parent, "cp_invoked")
      FileUtils.mkdir_p([src, tmp_root, fake_bin, empty_bin])

      create_file(src, "lib/sample.rb", "true\n")
      create_file(src, "exe/tool", "#!/usr/bin/env ruby\n", mode: 0o755)
      create_file(src, "ro_dir/readonly.rb", "true\n", mode: 0o444)
      File.symlink("sample.rb", File.join(src, "lib/link.rb"))
      File.chmod(0o555, File.join(src, "ro_dir"))

      fake_cp = File.join(fake_bin, "cp")
      File.write(fake_cp, <<~SH)
        #!/bin/sh
        echo "called" >> #{marker.inspect}
        dst=""
        for arg in "$@"; do
          dst="$arg"
        done
        mkdir -p "$dst/partial_ro"
        echo "junk" > "$dst/partial_ro/junk.txt"
        chmod 555 "$dst/partial_ro"
        exit 1
      SH
      File.chmod(0o755, fake_cp)

      previous_tmpdir = ENV["TMPDIR"]
      previous_path = ENV["PATH"]
      ENV["TMPDIR"] = tmp_root
      begin
        Rbymtnts::Workspace.open(src) do |ws0|
          ENV["PATH"] = "#{fake_bin}:#{previous_path}"
          Rbymtnts::Workspace.clone_from(ws0.dir) do |ws1|
            assert File.file?(marker), "Expected CoW cp command to be attempted before fallback"
            refute File.exist?(File.join(ws1.dir, "partial_ro")), "Partial CoW output must be cleaned before fallback"
            assert_equal "true\n", File.read(File.join(ws1.dir, "lib/sample.rb"))
            assert_equal 0o755, File.stat(File.join(ws1.dir, "exe/tool")).mode & 0o777
            assert_equal 0o555, File.stat(File.join(ws1.dir, "ro_dir")).mode & 0o777
            assert_equal 0o444, File.stat(File.join(ws1.dir, "ro_dir/readonly.rb")).mode & 0o777
            assert_equal "sample.rb", File.readlink(File.join(ws1.dir, "lib/link.rb"))
          end

          ENV["PATH"] = empty_bin
          Rbymtnts::Workspace.clone_from(ws0.dir) do |ws2|
            assert_equal "true\n", File.read(File.join(ws2.dir, "lib/sample.rb"))
            assert_equal 0o555, File.stat(File.join(ws2.dir, "ro_dir")).mode & 0o777
          end

          # cp exiting 0 without creating dst must still trigger copy_tree fallback
          File.write(fake_cp, "#!/bin/sh\nexit 0\n")
          File.chmod(0o755, fake_cp)
          ENV["PATH"] = "#{fake_bin}:#{previous_path}"
          Rbymtnts::Workspace.clone_from(ws0.dir) do |ws_noop_cp|
            assert_equal "true\n", File.read(File.join(ws_noop_cp.dir, "lib/sample.rb"))
            assert_equal 0o555, File.stat(File.join(ws_noop_cp.dir, "ro_dir")).mode & 0o777
          end

          # Platform-specific CoW command selection and unsupported platform (nil) fallback
          assert_equal ["cp", "-cRPp", "/src", "/dst"], ws0.send(:cow_clone_command, "/src", "/dst", platform: "arm64-darwin24")
          assert_equal ["cp", "-a", "--reflink=auto", "/src", "/dst"], ws0.send(:cow_clone_command, "/src", "/dst", platform: "x86_64-linux")
          assert_nil ws0.send(:cow_clone_command, "/src", "/dst", platform: "x86_64-freebsd14")

          File.delete(marker) if File.file?(marker)
          File.write(fake_cp, "#!/bin/sh\necho called > #{marker.inspect}\nexit 1\n")
          File.chmod(0o755, fake_cp)
          original_new = Rbymtnts::Workspace.method(:new)
          Rbymtnts::Workspace.define_singleton_method(:new) do |**kwargs|
            ws = original_new.call(**kwargs)
            ws.define_singleton_method(:cow_clone_command) { |_s, _d, platform: RUBY_PLATFORM| nil }
            ws
          end
          begin
            Rbymtnts::Workspace.clone_from(ws0.dir) do |ws_unsupported|
              refute File.file?(marker), "cp must not be spawned on unsupported platform"
              assert_equal "true\n", File.read(File.join(ws_unsupported.dir, "lib/sample.rb"))
            end
          ensure
            Rbymtnts::Workspace.singleton_class.send(:remove_method, :new)
          end

          ENV["PATH"] = previous_path
          existing_dst = File.join(parent, "existing_dst")
          Dir.mkdir(existing_dst)
          original_dir = File.stat(existing_dst)
          ws3 = Rbymtnts::Workspace.new(source_root: ws0.dir, dir: existing_dst, copy_exclude: []).populate_clone
          begin
            assert_equal original_dir.ino, File.stat(existing_dst).ino
            assert_equal "true\n", File.read(File.join(ws3.dir, "lib/sample.rb"))
            refute Dir.exist?(File.join(ws3.dir, File.basename(ws0.dir)))
          ensure
            ws3.cleanup
          end

          # Direct Workspace.clone_from with TMPDIR inside source_root must skip its own container_dir
          nested_tmp = File.join(ws0.dir, ".nested_tmp")
          Dir.mkdir(nested_tmp)
          ENV["TMPDIR"] = nested_tmp
          begin
            Rbymtnts::Workspace.clone_from(ws0.dir) do |ws_nested|
              assert_equal "true\n", File.read(File.join(ws_nested.dir, "lib/sample.rb"))
              assert_equal [], Dir.children(File.join(ws_nested.dir, ".nested_tmp"))
            end
            assert_equal [], Dir.children(nested_tmp)
          ensure
            ENV["TMPDIR"] = tmp_root
          end
        end

        assert_equal [], Dir.children(tmp_root)
      ensure
        ENV["PATH"] = previous_path
        ENV["TMPDIR"] = previous_tmpdir
        File.chmod(0o755, File.join(src, "ro_dir"))
        File.chmod(0o644, File.join(src, "ro_dir/readonly.rb"))
      end
    end
  end

  def test_populate_clone_checks_for_cancellation_while_filling_an_empty_directory
    Dir.mktmpdir do |parent|
      src = File.join(parent, "src")
      dst = File.join(parent, "dst")
      Dir.mkdir(dst)
      create_file(src, "a.rb", "true\n")
      create_file(src, "b.rb", "false\n")
      workspace = Rbymtnts::Workspace.new(source_root: src, dir: dst)
      cancel_after_first_file = -> {
        raise Rbymtnts::InterruptedError.new("INT") unless Dir.empty?(dst)
      }

      assert_raises(Rbymtnts::InterruptedError) { workspace.populate_clone(check_cancelled: cancel_after_first_file) }
      assert_operator Dir.children(dst).size, :<, 2
    end
  end

  def test_populate_clone_refuses_occupied_destinations_and_symlinks
    Dir.mktmpdir do |parent|
      src = File.join(parent, "src")
      dst = File.join(parent, "dst")
      create_file(src, "sample.rb", "true\n")
      create_file(dst, ".keep", "caller data")
      file = File.join(dst, ".keep")
      empty = File.join(parent, "empty")
      Dir.mkdir(empty)
      link = File.join(parent, "link")
      broken = File.join(parent, "broken")
      File.symlink(empty, link)
      File.symlink("missing", broken)

      [dst, file, link, broken].each do |path|
        workspace = Rbymtnts::Workspace.new(source_root: src, dir: path)
        error = assert_raises(Rbymtnts::ExecutionError) { workspace.populate_clone }
        assert_includes error.message, path
      end

      assert_equal [".keep"], Dir.children(dst)
      assert_equal "caller data", File.read(file)
      assert_equal empty, File.readlink(link)
      assert_empty Dir.children(empty)
      assert_equal "missing", File.readlink(broken)
      refute File.exist?(File.join(parent, "missing"))
    end
  end

  def test_populate_clone_creates_an_absent_destination_outside_a_private_container
    Dir.mktmpdir do |parent|
      src = File.join(parent, "src")
      dst = File.join(parent, "dst")
      create_file(src, "sample.rb", "true\n")
      create_file(src, "tmp/skipped", "local")
      workspace = Rbymtnts::Workspace.new(source_root: src, dir: dst)

      assert_same workspace, workspace.populate_clone
      assert_equal ["sample.rb"], Dir.children(dst)
      assert_equal "true\n", File.read(File.join(dst, "sample.rb"))
    end
  end

  def test_clone_from_terminates_cow_process_and_cleans_up_on_cancellation
    Dir.mktmpdir do |parent|
      src = File.join(parent, "project")
      tmp_root = File.join(parent, "tmp")
      fake_bin = File.join(parent, "fake_bin")
      pid_file = File.join(parent, "cp.pid")
      FileUtils.mkdir_p([src, tmp_root, fake_bin])
      create_file(src, "lib/sample.rb", "true\n")

      fake_cp = File.join(fake_bin, "cp")
      File.write(fake_cp, <<~SH)
        #!/bin/sh
        trap '' TERM
        dst=""
        for arg in "$@"; do
          dst="$arg"
        done
        mkdir -p "$dst/partial_ro"
        echo "junk" > "$dst/partial_ro/junk.txt"
        chmod 555 "$dst/partial_ro"
        echo $$ > #{pid_file.inspect}.tmp
        mv #{pid_file.inspect}.tmp #{pid_file.inspect}
        sleep 10
      SH
      File.chmod(0o755, fake_cp)

      previous_tmpdir = ENV["TMPDIR"]
      previous_path = ENV["PATH"]
      ENV["TMPDIR"] = tmp_root
      ENV["PATH"] = "#{fake_bin}:#{previous_path}"
      begin
        Rbymtnts::Workspace.open(src) do |ws0|
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          assert_raises(Rbymtnts::InterruptedError) do
            Rbymtnts::Workspace.clone_from(ws0.dir, check_cancelled: -> {
              raise Rbymtnts::InterruptedError.new("INT") if File.file?(pid_file)
            }) {}
          end
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

          assert_operator elapsed, :<, 2.5, "Stubborn CoW cp must be terminated promptly on cancel"
          assert File.file?(pid_file)
          refute process_alive?(Integer(File.read(pid_file).strip))

          File.delete(pid_file)
          assert_raises(Rbymtnts::InterruptedError) do
            Rbymtnts::Workspace.clone_from(ws0.dir, check_cancelled: -> {
              raise Rbymtnts::InterruptedError.new("INT")
            }) {}
          end
          refute File.file?(pid_file), "cp must not be spawned when already cancelled"

          term_marker = File.join(parent, "term_received")
          File.write(fake_cp, <<~SH)
            #!/bin/sh
            trap 'echo term > #{term_marker.inspect}; exit 0' TERM
            echo $$ > #{pid_file.inspect}.tmp
            mv #{pid_file.inspect}.tmp #{pid_file.inspect}
            sleep 10 &
            wait $!
          SH
          File.chmod(0o755, fake_cp)
          assert_raises(Rbymtnts::InterruptedError) do
            Rbymtnts::Workspace.clone_from(ws0.dir, check_cancelled: -> {
              raise Rbymtnts::InterruptedError.new("INT") if File.file?(pid_file)
            }) {}
          end
          assert File.file?(term_marker), "CoW cp must receive SIGTERM before SIGKILL"

          # Cancellation arriving right after cp exits must still raise and clean up
          done_pid_file = File.join(parent, "done_cp.pid")
          File.write(fake_cp, <<~SH)
            #!/bin/sh
            dst=""
            for arg in "$@"; do
              dst="$arg"
            done
            mkdir -p "$dst"
            echo $$ > #{done_pid_file.inspect}.tmp
            mv #{done_pid_file.inspect}.tmp #{done_pid_file.inspect}
            exit 0
          SH
          File.chmod(0o755, fake_cp)
          assert_raises(Rbymtnts::InterruptedError) do
            Rbymtnts::Workspace.clone_from(ws0.dir, check_cancelled: -> {
              if File.file?(done_pid_file) && !process_alive?(Integer(File.read(done_pid_file).strip))
                raise Rbymtnts::InterruptedError.new("INT")
              end
            }) {}
          end

          # Process.detach failure after Kernel.spawn must terminate/reap cp (SIGTERM -> SIGKILL) without zombies
          detach_pid_file = File.join(parent, "detach_cp.pid")
          File.write(fake_cp, <<~SH)
            #!/bin/sh
            trap '' TERM
            echo $$ > #{detach_pid_file.inspect}.tmp
            mv #{detach_pid_file.inspect}.tmp #{detach_pid_file.inspect}
            sleep 5
          SH
          File.chmod(0o755, fake_cp)
          original_detach = Process.method(:detach)
          [ThreadError, SecurityError].each do |detach_error|
            File.delete(detach_pid_file) if File.file?(detach_pid_file)
            spawned_pid = nil
            Process.singleton_class.send(:remove_method, :detach)
            Process.define_singleton_method(:detach) do |pid|
              spawned_pid = pid
              deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
              sleep 0.02 until File.file?(detach_pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
              raise detach_error, "simulated detach failure"
            end
            begin
              if detach_error == ThreadError
                Rbymtnts::Workspace.clone_from(ws0.dir) do |ws_reaped|
                  assert_equal "true\n", File.read(File.join(ws_reaped.dir, "lib/sample.rb"))
                end
              else
                assert_raises(detach_error) { Rbymtnts::Workspace.clone_from(ws0.dir) {} }
              end
            ensure
              Process.singleton_class.send(:remove_method, :detach)
              Process.define_singleton_method(:detach, original_detach)
            end
            refute_nil spawned_pid
            refute process_alive?(spawned_pid), "Spawned cp must be killed when Process.detach raises #{detach_error}"
            assert_raises(Errno::ECHILD) { Process.waitpid(spawned_pid, Process::WNOHANG) }
          end
        end

        assert_equal [], Dir.children(tmp_root)
      ensure
        ENV["PATH"] = previous_path
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_cleanup_raises_when_directory_remains_unremovable_after_permission_restore
    Dir.mktmpdir do |parent|
      locked_parent = File.join(parent, "locked_parent")
      ws_dir = File.join(locked_parent, "ws")
      FileUtils.mkdir_p(ws_dir)
      File.write(File.join(ws_dir, "a.rb"), "true\n")
      ws = Rbymtnts::Workspace.new(source_root: parent, dir: ws_dir)

      File.chmod(0o555, locked_parent)
      begin
        assert_raises(Errno::EACCES) { ws.cleanup }
      ensure
        File.chmod(0o755, locked_parent)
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
