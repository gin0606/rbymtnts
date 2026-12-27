# frozen_string_literal: true

require "prism"

module Rbymtnts
  class RubySource < SourceFile
    def initialize(bytes, file_path:)
      super(bytes)
      @parse_result = parse_ruby(bytes)
      raise syntax_error(@parse_result.errors, file_path) unless @parse_result.success?
    end

    def encoding
      @parse_result.source.encoding
    end

    def erb_template
      nil
    end

    def method_scope(name)
      name
    end

    def edit(_mutator_name, location, replacement)
      build_edit(location.start_offset, location.end_offset, replacement)
    end

    def syntax_valid?(edit)
      Prism.parse_success?(edit.mutated_bytes, version: Generator::PRISM_VERSION)
    end
  end
end
