# frozen_string_literal: true

module Rbymtnts
  module OutputExcerpt
    MAX_BYTES = 4096
    HEAD_BYTES = 1024
    TRUNCATION_MARKER = "\n... [truncated] ...\n"
    TAIL_BYTES = MAX_BYTES - HEAD_BYTES - TRUNCATION_MARKER.bytesize

    def self.truncate(text)
      scrubbed = Mutation.utf8_display(text)
      return scrubbed if scrubbed.bytesize <= MAX_BYTES

      "#{head_slice(scrubbed, HEAD_BYTES)}#{TRUNCATION_MARKER}#{tail_slice(scrubbed, TAIL_BYTES)}"
    end

    def self.head_slice(str, max_bytes)
      cut = max_bytes
      cut -= 1 while (str.getbyte(cut).to_i & 0xC0) == 0x80
      str.byteslice(0, cut).to_s
    end
    private_class_method :head_slice

    def self.tail_slice(str, max_bytes)
      start = str.bytesize - max_bytes
      start += 1 while (str.getbyte(start).to_i & 0xC0) == 0x80
      str.byteslice(start..).to_s
    end
    private_class_method :tail_slice
  end
end
