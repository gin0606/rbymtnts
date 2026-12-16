# frozen_string_literal: true

# Minimal stand-in for the validation declarations of ActiveRecord::Base, so that end-to-end tests
# can load models without depending on Rails. Only the options the tests use are supported.
module ActiveRecord
  class StrictValidationFailed < StandardError; end

  class Errors
    def initialize
      @attribute_names = []
    end

    attr_reader :attribute_names

    def add(attribute, _message = :invalid)
      @attribute_names |= [attribute]
    end

    def empty? = @attribute_names.empty?

    def clear = @attribute_names.clear
  end

  class Base
    class << self
      def validations
        inherited = (superclass < Base) ? superclass.validations : []
        inherited + own_validations
      end

      def validates(*attributes, presence: false)
        validates_presence_of(*attributes) if presence
      end

      def validates!(*attributes, presence: false)
        return unless presence

        validates_each(*attributes) { |_record, attribute, value| raise StrictValidationFailed, "#{attribute} is blank" if blank?(value) }
      end

      def validates_presence_of(*attributes)
        validates_each(*attributes) { |record, attribute, value| record.errors.add(attribute, :blank) if blank?(value) }
      end

      def validates_each(*attributes, &block)
        own_validations << ->(record) { attributes.each { |attribute| block.call(record, attribute, record.public_send(attribute)) } }
      end

      def validate(*methods, &block)
        methods.each { |method| own_validations << ->(record) { record.send(method) } }
        own_validations << ->(record) { record.instance_exec(&block) } if block
      end

      def validates_with(*validators, **options)
        validators.each { |validator| own_validations << ->(record) { validator.new(**options).validate(record) } }
      end

      private

      def own_validations = (@own_validations ||= [])

      def blank?(value) = value.nil? || value.to_s.strip.empty?
    end

    def initialize(**attributes)
      attributes.each { |name, value| public_send(:"#{name}=", value) }
    end

    def errors = (@errors ||= Errors.new)

    def valid?
      errors.clear
      self.class.validations.each { |validation| validation.call(self) }
      errors.empty?
    end
  end
end
