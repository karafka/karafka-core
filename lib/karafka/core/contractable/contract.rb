# frozen_string_literal: true

module Karafka
  module Core
    module Contractable
      # Base contract for all the contracts that check data format
      #
      # @note This contract does NOT support rules inheritance as it was never needed in Karafka
      class Contract
        extend Core::Configurable

        # Constant representing a miss during dig
        # We use it as a result value not to return an array with found object and a state to
        # prevent additional array allocation
        DIG_MISS = Object.new

        # Empty array for scope default to avoid allocating a new Array on each
        # `#call` / `#validate!` invocation. Safe because scope is never mutated - it is only
        # used in `scope + rule.path` which creates a new Array.
        EMPTY_ARRAY = [].freeze

        private_constant :DIG_MISS, :EMPTY_ARRAY

        # Yaml based error messages data
        setting(:error_messages)

        # Class level API definitions
        class << self
          # @return [Array<Rule>] all the validation rules defined for a given contract
          attr_reader :rules

          # Gives each contract its own rules accumulator, so {.rules} is an Array also for a
          # contract that defines no rules and `#call` needs no fallback
          #
          # @param subclass [Class] new contract class
          def inherited(subclass)
            super
            subclass.init_accu
          end

          # Allows for definition of a scope/namespace for nested validations
          #
          # @param path [Symbol] path in the hash for nesting
          #
          # @example
          #   nested(:key) do
          #     required(:inside) { |inside| inside.is_a?(String) }
          #   end
          def nested(path, &)
            init_accu
            @nested << path
            begin
              instance_eval(&)
            ensure
              # Always pop, even if the block raises. Otherwise a rescued exception during
              # contract definition would leave `path` on @nested and prefix it onto every rule
              # defined afterwards.
              @nested.pop
            end
          end

          # Defines a rule for a required field (required means, that will automatically create an
          # error if missing)
          #
          # @param keys [Array<Symbol>] single or full path
          # @param block [Proc] validation rule, called with `(value, data, errors, contract)`.
          #   It returns `true` when the value is valid. A String is used as the error message.
          #   `false` or `nil` reports the `:format` error key. Any other value (e.g. a Symbol) is
          #   used as the error key to look up in the error messages.
          #
          # @note Only `true` means valid. Any other truthy value is an error key, so a block
          #   ending with e.g. `value =~ regexp` (which returns `0` on a match) reports an error,
          #   and building its message raises `KeyError` when no such key is defined.
          def required(*keys, &block)
            init_accu
            add_rule(@nested + keys, :required, block)
          end

          # Defines a rule for an optional field. A missing key is not an error, but a present
          # key is validated, also when its value is `nil`.
          #
          # @param keys [Array<Symbol>] single or full path
          # @param block [Proc] validation rule, with the same arguments and return values as in
          #   {.required}
          def optional(*keys, &block)
            init_accu
            add_rule(@nested + keys, :optional, block)
          end

          # Defines a virtual rule that validates the whole data rather than a single key. Unlike
          # `required`/`optional`, the block receives the full data and returns its own errors.
          #
          # @param block [Proc] validation rule, called with `(data, errors, contract)`. It must
          #   return either a non-Array (`true`/`nil`/`false`) for "no errors", or an `Array` of
          #   `[path, message]` error pairs (where `path` is itself an `Array` of symbols).
          #
          # @note The returned error `Array` is owned by the contract: `#call` prepends the current
          #   scope onto each pair in place and collects them, so a rule must return a freshly
          #   built `Array` on every call. Returning a memoized, shared or frozen `Array` is not
          #   supported -- in-place scoping would accumulate the prefix across validations (or
          #   raise `FrozenError`). Build the result in the block (e.g. `[[%i[id], :invalid]]`)
          #   rather than returning a constant.
          #
          # @note A virtual rule cannot be defined inside `nested`: its block receives the root
          #   data (also when it is not a Hash) and its error paths start at the root. Define
          #   virtual rules outside of `nested` and use full paths in the returned errors.
          #
          # @raise [Errors::InvalidRuleError] when called inside a `nested` block, with the nested
          #   path as the message
          def virtual(&block)
            init_accu

            raise Errors::InvalidRuleError, @nested.join(".") unless @nested.empty?

            @rules << Rule.new([], :virtual, block).freeze
          end

          protected

          # Initializes nestings and rules building accumulator
          def init_accu
            @nested ||= []
            @rules ||= []
          end

          private

          # @param path [Array<Symbol>] full path of the validated key
          # @param type [Symbol] `:required` or `:optional`
          # @param block [Proc] validation rule
          def add_rule(path, type, block)
            @rules << Rule.new(path, type, block, (path.length == 1) ? path[0] : nil).freeze
          end
        end

        init_accu

        # Runs the validation
        #
        # The per-rule handling is inlined instead of dispatching to per-type methods because
        # this runs per rule per validation, including the per-message validations in
        # WaterDrop. Required and optional rules share the whole flow except the missing-key
        # handling. `DIG_MISS` is compared via `#equal?` so we never dispatch `#==` to the
        # validated (user-provided) values.
        #
        # For the same reason rules are iterated with `while` instead of `#each` (no block call per
        # rule), and root level keys, which are most of the rules, are fetched directly via the
        # precomputed `rule.key` instead of going through `#dig`.
        #
        # @param data [Hash] hash with data we want to validate
        # @param scope [Array<String>] scope of this contract (if any) or empty array if no parent
        #   scope is needed if contract starts from root
        # @return [Result] validation result
        def call(data, scope: EMPTY_ARRAY)
          errors = []

          # A non-Hash root has no keys to dig; resolve it once here so #dig stays on its lean
          # fast path and is only invoked with a Hash. Non-Hash data makes every required rule
          # report missing, consistent with the non-Hash intermediate handling inside #dig.
          data_is_hash = data.is_a?(Hash)

          rules = self.class.rules
          index = 0

          while (rule = rules[index])
            # Needs to happen before any `next`
            index += 1

            if rule.type == :virtual
              result = rule.validator.call(data, errors, self)

              # A virtual rule signals "no errors" with any non-Array result (true, but also a
              # falsy `nil`/`false` returned by e.g. `condition && [[...], :err]`). Only an Array
              # of error pairs is iterated; previously a `false` return reached `false.each` and
              # raised NoMethodError (a `nil` return was already tolerated by the safe navigation).
              next unless result.is_a?(Array)

              # Apply the scope prefix in place on the rule's returned pairs and collect them
              # directly. Per the `virtual` contract the rule hands back a freshly built Array
              # each call (see `Contract.virtual`), so mutating it here is safe and avoids allocating a
              # new pair per error.
              result.each do |sub_result|
                sub_result[0] = scope + sub_result[0]
              end

              errors.push(*result)
            else
              for_checking = if !data_is_hash
                DIG_MISS
              elsif (key = rule.key)
                data.fetch(key, DIG_MISS)
              else
                dig(data, rule.path)
              end

              if DIG_MISS.equal?(for_checking)
                errors << [scope + rule.path, :missing] if rule.type == :required
              else
                result = rule.validator.call(for_checking, data, errors, self)

                next if result == true

                errors << [scope + rule.path, result || :format]
              end
            end
          end

          return Result.success if errors.empty?

          Result.new(errors, self)
        end

        # Runs the validation like `#call`, but raises instead of returning a failed `Result`
        #
        # @param data [Hash] data for validation
        # @param error_class [Class] error class that should be used when validation fails
        # @param scope [Array<String>] scope of this contract (if any) or empty array if no parent
        #   scope is needed if contract starts from root
        # @return [Boolean] true
        # @raise [StandardError] any error provided in the error_class that inherits from the
        #   standard error
        def validate!(data, error_class, scope: EMPTY_ARRAY)
          result = call(data, scope: scope)

          return true if result.success?

          raise error_class, result.errors
        end

        private

        # Tries to dig for a given key in a hash and returns it with indication whether or not it
        # was possible to find it (dig returns nil and we don't know if it wasn't the digged key
        # value)
        #
        # Single-key paths do not get here, as `#call` fetches them directly.
        #
        # Uses `Hash#fetch` with the `DIG_MISS` sentinel as the default, which resolves presence
        # and value in a single hash lookup instead of a `key?` check followed by `[]`. This
        # runs per rule per validation, including the per-message validations in WaterDrop,
        # hence the lookup count matters. `fetch` with a default ignores `default_proc`, same
        # as the previous `key?` based logic.
        #
        # @param data [Hash]
        # @param keys [Array<Symbol>]
        # @return [DIG_MISS, Object] found element or DIG_MISS indicating that not found
        def dig(data, keys)
          if keys.length == 2
            mid = data.fetch(keys[0], DIG_MISS)

            return DIG_MISS if DIG_MISS.equal?(mid)
            return DIG_MISS unless mid.is_a?(Hash)

            mid.fetch(keys[1], DIG_MISS)
          else
            current = data

            keys.each do |nesting|
              return DIG_MISS unless current.is_a?(Hash)

              current = current.fetch(nesting, DIG_MISS)

              return DIG_MISS if DIG_MISS.equal?(current)
            end

            current
          end
        end
      end
    end
  end
end
