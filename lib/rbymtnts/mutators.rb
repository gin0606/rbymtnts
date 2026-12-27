# frozen_string_literal: true

module Rbymtnts
  module Mutators
    DEFAULT_REGISTRY = {
      Boolean::NAME => Boolean,
      Conditional::NAME => Conditional,
      CaseBranch::NAME => CaseBranch,
      RescueBody::NAME => RescueBody,
      RescueExceptionRemoval::NAME => RescueExceptionRemoval,
      RescueClauseRemoval::NAME => RescueClauseRemoval,
      Logical::NAME => Logical,
      LogicalSideRemoval::NAME => LogicalSideRemoval,
      Comparison::NAME => Comparison,
      Arithmetic::NAME => Arithmetic,
      RangeBoundary::NAME => RangeBoundary,
      MethodBody::NAME => MethodBody,
      BlockBody::NAME => BlockBody,
      DefaultArgument::NAME => DefaultArgument,
      MethodCall::NAME => MethodCall,
      TimeDirection::NAME => TimeDirection,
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
      ErbOutputRemoval::NAME => ErbOutputRemoval,
      ErbBlockBody::NAME => ErbBlockBody,
      RailsValidationRemoval::NAME => RailsValidationRemoval,
      RailsValidationOption::NAME => RailsValidationOption,
      RailsCallbackRemoval::NAME => RailsCallbackRemoval,
      RailsCallbackOption::NAME => RailsCallbackOption,
      RailsScopeRemoval::NAME => RailsScopeRemoval,
      RailsNormalizesRemoval::NAME => RailsNormalizesRemoval,
      RailsArOrder::NAME => RailsArOrder,
      RailsArQuery::NAME => RailsArQuery,
      RailsHttpStatus::NAME => RailsHttpStatus
    }.freeze

    OPTIONAL_REGISTRY = {
      AliasSwap::NAME => AliasSwap,
      FindDetectSwap::NAME => FindDetectSwap,
      CardinalitySwap::NAME => CardinalitySwap,
      VisibilityRemoval::NAME => VisibilityRemoval,
      RailsPersistence::NAME => RailsPersistence,
      ArgumentRemoval::NAME => ArgumentRemoval,
      ArgumentSwap::NAME => ArgumentSwap,
      SymbolLiteral::NAME => SymbolLiteral,
      RailsAssociationDependent::NAME => RailsAssociationDependent,
      MethodChainRemoval::NAME => MethodChainRemoval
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
