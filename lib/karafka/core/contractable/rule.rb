# frozen_string_literal: true

module Karafka
  module Core
    module Contractable
      # Representation of a single validation rule
      #
      # `key` is the only element of a single-key `path`, precomputed for a direct fetch during the
      # validation. It is `nil` for nested paths and virtual rules.
      Rule = Struct.new(:path, :type, :validator, :key)
    end
  end
end
