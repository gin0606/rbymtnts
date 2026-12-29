# frozen_string_literal: true

module Rbymtnts
  module Mutators
    # For mutators that need to know where the tags of an ERB template are.
    module ErbContext
      # Anything but blanks, `;` and comments.
      CODE = /\A(?:[\s;]|#.*)*+./n

      # nil while the file is not a template.
      attr_accessor :erb_template
    end
  end
end
