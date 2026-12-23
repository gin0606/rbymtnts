# frozen_string_literal: true

require "json"

module Rbymtnts
  module Reporter
    class Jsonl
      SCHEMA_VERSION = 1

      def self.open(path)
        io = File.open(path, "wb")
        succeeded = false
        begin
          result = yield(new(io))
          succeeded = true
          result
        ensure
          begin
            io.close
          rescue IOError, SystemCallError
            raise if succeeded
          end
        end
      end

      def initialize(io)
        @io = io
        @mutex = Mutex.new
      end

      def write_header(file_digests:)
        write_record(
          "type" => "header",
          "schema_version" => SCHEMA_VERSION,
          "rbymtnts_version" => Rbymtnts::VERSION,
          "file_digests" => Json.serialize_file_digests(file_digests)
        )
      end

      def write_mutation(result)
        write_record({"type" => "mutation"}.merge(Json.serialize_result(result)))
      end

      def write_summary(run_result)
        write_record(
          {"type" => "summary"}
            .merge(Json.serialize_summary(run_result.summary))
            .merge(
              "baseline_duration" => run_result.baseline_duration,
              "timeout_seconds" => run_result.timeout
            )
            .merge(Json.serialize_test_commands(run_result))
        )
      end

      private

      def write_record(payload)
        line = "#{JSON.generate(payload)}\n"
        @mutex.synchronize do
          @io.write(line)
          @io.flush
        end
      end
    end
  end
end
