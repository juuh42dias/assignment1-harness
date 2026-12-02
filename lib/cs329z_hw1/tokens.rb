# frozen_string_literal: true

module Cs329zHw1
  module Tokens
    CHARS_PER_TOKEN = 4
    MESSAGE_OVERHEAD = 4

    module_function

    def count_tokens(text)
      (text.to_s.length.to_f / CHARS_PER_TOKEN).ceil
    end

    def count_message_tokens(messages)
      messages.sum { |m| count_tokens(m["content"]) + MESSAGE_OVERHEAD }
    end
  end
end
