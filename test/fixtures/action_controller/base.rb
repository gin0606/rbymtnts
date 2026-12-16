# frozen_string_literal: true

# Minimal stand-in for the action callbacks of ActionController::Base, so that end-to-end tests
# can run controllers without depending on Rails. Only the options the tests use are supported:
# a halting before callback (one that renders) skips the action and the after callbacks, and a
# skip with `only:` keeps the callback for the other actions.
module ActionController
  class Base
    class << self
      def callback_chain
        @callback_chain ||= (superclass < Base) ? superclass.callback_chain.map { |callback| callback.merge(skipped: callback[:skipped].dup) } : []
      end

      %i[before after around].each do |kind|
        define_method(:"#{kind}_action") do |*filters, only: nil, &block|
          insert_callbacks(kind, filters, block, only, prepend: false)
        end

        define_method(:"prepend_#{kind}_action") do |*filters, only: nil, &block|
          insert_callbacks(kind, filters, block, only, prepend: true)
        end

        alias_method :"append_#{kind}_action", :"#{kind}_action"

        define_method(:"skip_#{kind}_action") do |*filters, only: nil|
          callback_chain.each do |callback|
            next unless callback[:kind] == kind && filters.include?(callback[:filter])

            only ? callback[:skipped].concat(Array(only).map(&:to_s)) : callback[:skipped] = :all
          end
        end
      end

      private

      def insert_callbacks(kind, filters, block, only, prepend:)
        callbacks = (filters + [block].compact).map { |filter| {kind:, filter:, only: only && Array(only).map(&:to_s), skipped: []} }
        prepend ? callback_chain.unshift(*callbacks) : callback_chain.push(*callbacks)
      end
    end

    attr_reader :params, :status, :body, :headers

    def initialize(params = {})
      @params = params
      @headers = {}
    end

    def process(action)
      @action_name = action.to_s
      callbacks = self.class.callback_chain.select { |callback| applies?(callback) }
      callbacks.select { |callback| callback[:kind] == :before }.each do |callback|
        invoke(callback[:filter])
        return self if performed?
      end
      arounds = callbacks.select { |callback| callback[:kind] == :around }
      arounds.reverse.inject(-> { public_send(action) }) { |inner, callback| -> { invoke(callback[:filter], inner) } }.call
      callbacks.select { |callback| callback[:kind] == :after }.each { |callback| invoke(callback[:filter]) }
      self
    end

    def performed? = !@status.nil?

    def render(plain:, status: 200)
      @status = status
      @body = plain
    end

    def head(status)
      @status = status
      @body = ""
    end

    private

    def applies?(callback)
      skipped = callback[:skipped]
      only = callback[:only]
      skipped != :all && !skipped.include?(@action_name) && (only.nil? || only.include?(@action_name))
    end

    def invoke(filter, inner = nil)
      if filter.is_a?(Symbol)
        inner ? send(filter, &inner) : send(filter)
      else
        inner ? filter.call(self, inner) : instance_exec(self, &filter)
      end
    end
  end
end
