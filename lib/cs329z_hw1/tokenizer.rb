# frozen_string_literal: true

module Cs329zHw1
  module Tokenizer
    TOKEN = /[a-z0-9]+/

    module_function

    def tokenize(text)
      text.to_s.downcase.scan(TOKEN)
    end
  end
end
