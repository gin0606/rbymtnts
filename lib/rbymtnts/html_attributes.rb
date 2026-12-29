# frozen_string_literal: true

require "strscan"

module Rbymtnts
  # Finds the values of attributes in HTML from `ErbTags#masked`.
  class HtmlAttributes
    COMMENT = /<!--.*?(?:-->|\z)/mn
    # Its name is empty if an ERB tag gives it.
    START_TAG = /<([a-z][\w:.-]*+(?=[\s\/>\0\x01])|(?=\0))/in
    # Elements that hold text in which `<` does not start another.
    RAW_TEXT = /\A(?:script|style|textarea|title)\z/in
    # With blanks around its `=`, it may be an assignment in JavaScript.
    ATTRIBUTE = /([\w:@.\0-]++)(?:=(?:"([^"]*+)"|'([^']*+)'|([^\s"'=<>`]++)))?+/n
    # Up to the end of a start tag. Does not match code with `<`, or a tag with a quote missing or too many.
    ATTRIBUTES = /(?:[\s\/\x01]++|#{ATTRIBUTE})*+>/n
    OTHER_ATTRIBUTES = /(?:"[^"]*+"|'[^']*+'|[^"'>])*+>/n
    STYLE_NAME = /\A(?:class|style)\z/in
    # A value with this may be one without its closing quote that goes on to a quote in the text.
    MARKUP = /<[a-z\/!]/in
    DATA_ATTRIBUTE = /(?<![\w:\[-])data-(?!\[)[^\s\/>="']+\s*=\s*\\?(?:"[^"]*|'[^']*|[^\s>]*)/in

    def initialize(html)
      @html = html
    end

    # The ranges of the values of `class` and `style`, without those that may not be what they look like.
    def style_values
      values = [] #: Array[Range[Integer]]
      scanner = StringScanner.new(@html)
      until scanner.eos?
        next if scanner.skip(COMMENT)
        next scanner.skip(/.[^<]*/mn) unless scanner.skip(START_TAG)

        element = scanner[1].to_s
        start_offset = scanner.pos
        if scanner.skip(ATTRIBUTES)
          values.concat(style_values_in(start_offset...scanner.pos))
        else
          scanner.skip(OTHER_ATTRIBUTES) || scanner.terminate
        end
        scanner.skip_until(/(?=<\/#{element})/in) || scanner.terminate if element.match?(RAW_TEXT)
      end
      values
    end

    # The ranges of all that looks like a `data-*` attribute, wherever it is.
    def data_attributes
      matches(DATA_ATTRIBUTE, @html).map { |match| range_of(match, 0) }
    end

    private

    def style_values_in(range)
      matches(ATTRIBUTE, @html.byteslice(range).to_s).filter_map do |match|
        group = (2..4).find { |index| match[index] }
        next unless group && match[1].to_s.match?(STYLE_NAME) && !match[group].to_s.match?(MARKUP)

        value = range_of(match, group)
        (range.begin + value.begin)...(range.begin + value.end)
      end
    end

    def matches(pattern, text)
      matches = [] #: Array[MatchData]
      text.scan(pattern) do
        match = Regexp.last_match #: MatchData
        matches << match
      end
      matches
    end

    def range_of(match, group)
      start_offset, end_offset = match.byteoffset(group) #: [Integer, Integer]
      start_offset...end_offset
    end
  end
end
