# frozen_string_literal: true

# Minimal stand-in for the validation, callback, scope and persistence methods of ActiveRecord::Base,
# so that end-to-end tests can load models without depending on Rails. Only the options the tests use
# are supported, `save` runs the callbacks of a create followed by its commit, and saved records
# are kept in memory for the scopes to query. As in Rails, the bang persistence methods raise when
# the record is invalid or a before_destroy callback throws :abort, and the others return false or
# the unsaved record.
module ActiveRecord
  class StrictValidationFailed < StandardError; end

  class RecordInvalid < StandardError; end

  class RecordNotDestroyed < StandardError; end

  class Relation
    include Enumerable

    def initialize(records, model = nil, conditions = {})
      @records = records
      @model = model
      @conditions = conditions
    end

    def all = self

    def where(**conditions)
      matching = @records.select { |record| conditions.all? { |name, value| record.public_send(name) == value } }
      Relation.new(matching, @model, @conditions.merge(conditions))
    end

    def order(name) = Relation.new(@records.sort_by { |record| record.public_send(name) }, @model, @conditions)

    def each(&) = @records.each(&)

    def first_or_create(**attributes, &) = first || @model.create(**@conditions, **attributes, &)

    def first_or_create!(**attributes, &) = first || @model.create!(**@conditions, **attributes, &)
  end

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
    CALLBACK_EVENTS = {
      after_initialize: [:after, :initialize], before_validation: [:before, :validation],
      before_save: [:before, :save], around_save: [:around, :save], after_save: [:after, :save],
      after_create_commit: [:after, :create_commit], before_destroy: [:before, :destroy]
    }.freeze

    class << self
      def callbacks(kind, event)
        inherited = (superclass < Base) ? superclass.callbacks(kind, event) : []
        inherited + own_callbacks.select { |callback| callback[:kind] == kind && callback[:event] == event }.map { |callback| callback[:filter] }
      end

      CALLBACK_EVENTS.each do |name, (kind, event)|
        define_method(name) do |*filters, &block|
          (filters + [block].compact).each { |filter| own_callbacks << {kind:, event:, filter:} }
        end
      end

      def validations
        inherited = (superclass < Base) ? superclass.validations : []
        inherited + own_validations
      end

      def records = (@records ||= [])

      def unscoped = Relation.new(records, self)

      def all = default_scopes.inject(unscoped) { |relation, scope| relation.instance_exec(&scope) }

      def where(**conditions) = all.where(**conditions)

      def create(**attributes, &block) = new(**attributes).tap { |record| block&.call(record) }.tap(&:save)

      def create!(**attributes, &block) = new(**attributes).tap { |record| block&.call(record) }.tap(&:save!)

      def find_or_create_by(**attributes, &) = where(**attributes).first_or_create(&)

      def find_or_create_by!(**attributes, &) = where(**attributes).first_or_create!(&)

      # Without unique indexes there is nothing to conflict with, so creating first is the same as finding first.
      def create_or_find_by(**attributes, &) = find_or_create_by(**attributes, &)

      def create_or_find_by!(**attributes, &) = find_or_create_by!(**attributes, &)

      def default_scopes
        inherited = (superclass < Base) ? superclass.default_scopes : []
        inherited + own_default_scopes
      end

      def default_scope(scope = nil, all_queries: nil, &block)
        own_default_scopes << (block || scope)
      end

      def scope(name, body, &block)
        extension = Module.new(&block) if block
        define_singleton_method(name) do |*args|
          relation = all.instance_exec(*args, &body)
          extension ? relation.extend(extension) : relation
        end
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

      def own_callbacks = (@own_callbacks ||= [])

      def own_default_scopes = (@own_default_scopes ||= [])

      def blank?(value) = value.nil? || value.to_s.strip.empty?
    end

    def initialize(**attributes)
      assign_attributes(attributes)
      run_callbacks(:initialize) {}
    end

    def errors = (@errors ||= Errors.new)

    def valid?
      errors.clear
      run_callbacks(:validation) { self.class.validations.each { |validation| validation.call(self) } }
      errors.empty?
    end

    def persisted? = !!@persisted

    def save
      return false unless valid?

      run_callbacks(:save) do
        self.class.records << self unless persisted?
        @persisted = true
      end
      run_callbacks(:create_commit) {}
      true
    end

    def save! = save || raise(RecordInvalid, "Validation failed: #{errors.attribute_names.join(", ")}")

    def assign_attributes(attributes) = attributes.each { |name, value| public_send(:"#{name}=", value) }

    def update(**attributes)
      assign_attributes(attributes)
      save
    end

    def update!(**attributes)
      assign_attributes(attributes)
      save!
    end

    def destroyed? = !!@destroyed

    def destroy
      completed = catch(:abort) do
        run_callbacks(:destroy) { self.class.records.delete(self) }
        true
      end
      return false unless completed

      @persisted = false
      @destroyed = true
      self
    end

    def destroy! = destroy || raise(RecordNotDestroyed, "Failed to destroy the record")

    private

    def run_callbacks(event, &action)
      self.class.callbacks(:before, event).each { |filter| invoke_callback(filter) }
      self.class.callbacks(:around, event).reverse.inject(action) { |inner, filter| -> { invoke_callback(filter, inner) } }.call
      self.class.callbacks(:after, event).each { |filter| invoke_callback(filter) }
    end

    def invoke_callback(filter, inner = nil)
      if filter.is_a?(Symbol)
        inner ? send(filter, &inner) : send(filter)
      else
        inner ? filter.call(self, inner) : instance_exec(self, &filter)
      end
    end
  end
end
