# frozen_string_literal: true

module Rbymtnts
  module Mutators
    DEFAULT_REGISTRY = {
      Boolean::NAME => Boolean,
      Conditional::NAME => Conditional,
      CaseBranch::NAME => CaseBranch,
      RescueBody::NAME => RescueBody,
      Logical::NAME => Logical,
      Comparison::NAME => Comparison,
      Arithmetic::NAME => Arithmetic,
      MethodBody::NAME => MethodBody,
      MethodCall::NAME => MethodCall,
      SafeNavigation::NAME => SafeNavigation,
      NumericLiteral::NAME => NumericLiteral,
      NumericBoundary::NAME => NumericBoundary,
      StringLiteral::NAME => StringLiteral,
      StringInterpolation::NAME => StringInterpolation,
      Heredoc::NAME => Heredoc,
      RegexpLiteral::NAME => RegexpLiteral,
      ArrayElementRemoval::NAME => ArrayElementRemoval,
      HashElementRemoval::NAME => HashElementRemoval,
      CollectionEmpty::NAME => CollectionEmpty,
      SuperclassRemoval::NAME => SuperclassRemoval,
      MixinRemoval::NAME => MixinRemoval,
      DeclarationRemoval::NAME => DeclarationRemoval,
      AttrAccessor::NAME => AttrAccessor,
      StatementRemoval::NAME => StatementRemoval,
      RailsValidationRemoval::NAME => RailsValidationRemoval,
      RailsCallbackRemoval::NAME => RailsCallbackRemoval,
      RailsScopeRemoval::NAME => RailsScopeRemoval
    }.freeze

    OPTIONAL_REGISTRY = {
      AliasSwap::NAME => AliasSwap,
      CardinalitySwap::NAME => CardinalitySwap,
      VisibilityRemoval::NAME => VisibilityRemoval,
      RailsPersistence::NAME => RailsPersistence,
      ArgumentRemoval::NAME => ArgumentRemoval,
      ArgumentSwap::NAME => ArgumentSwap,
      SymbolLiteral::NAME => SymbolLiteral,
      RailsAssociationDependent::NAME => RailsAssociationDependent,
      RailsNormalizesRemoval::NAME => RailsNormalizesRemoval,
      LogicalSideRemoval::NAME => LogicalSideRemoval,
      RangeBoundary::NAME => RangeBoundary,
      RailsArOrder::NAME => RailsArOrder,
      RailsArQuery::NAME => RailsArQuery,
      RailsValidationOption::NAME => RailsValidationOption,
      RailsCallbackOption::NAME => RailsCallbackOption,
      TimeDirection::NAME => TimeDirection,
      RailsHttpStatus::NAME => RailsHttpStatus
    }.freeze

    REGISTRY = DEFAULT_REGISTRY.merge(OPTIONAL_REGISTRY).freeze
    DEFAULT_NAMES = DEFAULT_REGISTRY.keys.freeze
    OPTIONAL_NAMES = OPTIONAL_REGISTRY.keys.freeze
    NAMES = REGISTRY.keys.freeze

    def self.default_mutators(rails_controller_superclasses: [])
      build(DEFAULT_NAMES, rails_controller_superclasses: rails_controller_superclasses)
    end

    def self.build(names, rails_controller_superclasses: [])
      RailsContext.parse_controller_superclasses(rails_controller_superclasses)
      names.map do |name|
        klass = REGISTRY.fetch(name) do
          raise ArgumentError, "Unknown mutator: #{name.inspect}"
        end
        mutator = klass.new
        case mutator
        when RailsContext
          mutator.rails_controller_superclasses = rails_controller_superclasses
        end
        mutator
      end
    end
  end
end
