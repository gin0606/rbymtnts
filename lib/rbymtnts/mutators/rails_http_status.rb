# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RailsHttpStatus
      include RailsContext

      NAME = "rails_http_status"
      STATUS_KEY = "status"
      HEAD_CALL = :head
      STATUS_OPTION_CALLS = %i[
        render
        redirect_to
        redirect_back
        redirect_back_or_to
        send_data
        send_file
      ].freeze

      OK_STATUS = "ok"
      NO_CONTENT_STATUS = "no_content"
      FOUND_STATUS = "found"
      SEE_OTHER_STATUS = "see_other"

      OK_TARGET_STATUSES = %w[
        continue
        switching_protocols
        processing
        early_hints
        created
        accepted
        non_authoritative_information
        no_content
        reset_content
        partial_content
        multi_status
        already_reported
        im_used
        not_modified
        bad_request
        unauthorized
        payment_required
        forbidden
        not_found
        method_not_allowed
        not_acceptable
        proxy_authentication_required
        request_timeout
        conflict
        gone
        length_required
        precondition_failed
        content_too_large
        payload_too_large
        request_entity_too_large
        uri_too_long
        request_uri_too_long
        unsupported_media_type
        range_not_satisfiable
        requested_range_not_satisfiable
        expectation_failed
        misdirected_request
        unprocessable_content
        unprocessable_entity
        locked
        failed_dependency
        too_early
        upgrade_required
        precondition_required
        too_many_requests
        request_header_fields_too_large
        unavailable_for_legal_reasons
        internal_server_error
        not_implemented
        bad_gateway
        service_unavailable
        gateway_timeout
        http_version_not_supported
        variant_also_negotiates
        insufficient_storage
        loop_detected
        bandwidth_limit_exceeded
        not_extended
        network_authentication_required
      ].freeze

      FOUND_TARGET_STATUSES = %w[
        multiple_choices
        moved_permanently
        see_other
        use_proxy
        temporary_redirect
        permanent_redirect
      ].freeze

      STATUS_REPLACEMENTS = OK_TARGET_STATUSES.to_h { |status| [status, OK_STATUS] }
        .merge(FOUND_TARGET_STATUSES.to_h { |status| [status, FOUND_STATUS] })
        .merge(
          OK_STATUS => NO_CONTENT_STATUS,
          FOUND_STATUS => SEE_OTHER_STATUS
        )
        .freeze

      def name
        NAME
      end

      def mutate(node)
        @target_calls = record_target_calls(node) if node.is_a?(Prism::ProgramNode)
        return [] unless node.is_a?(Prism::CallNode) && @target_calls&.include?(node)

        mutate_response_call(node)
      end

      private

      def record_target_calls(program)
        targets = Set.new.compare_by_identity #: Set[Prism::Node]
        controller_method_bodies(program).each do |body|
          collect_response_calls(body, targets)
        end
        targets
      end

      def controller_method_bodies(program)
        bodies = [] #: Array[Prism::Node]
        stack = [program] #: Array[Prism::Node]
        while (current = stack.pop)
          bodies.concat(extract_scope_bodies(current))
          stack.concat(current.compact_child_nodes)
        end
        bodies
      end

      def extract_scope_bodies(node)
        case node
        when Prism::ClassNode
          rails_controller_class?(node) ? scope_method_bodies(node.body) : []
        when Prism::ModuleNode
          rails_controller_concern?(node) ? scope_method_bodies(node.body, included_blocks(node)) : []
        else
          []
        end
      end

      def included_blocks(module_node)
        blocks = Set.new.compare_by_identity #: Set[Prism::Node]
        concern_block_calls(module_node).each do |call|
          next unless call.name == :included

          block = call.block
          blocks.add(block) if block.is_a?(Prism::BlockNode) # rbymtnts:disable conditional -- Steep type narrowing (concern_block_call? already requires Prism::BlockNode)
        end
        blocks
      end

      def scope_method_bodies(root_body, included_blocks = nil)
        bodies = [] #: Array[Prism::Node]
        stack = [root_body] #: Array[Prism::Node?]
        while (current = stack.pop)
          if current.is_a?(Prism::DefNode)
            body = current.body
            bodies << body if current.receiver.nil? && body
          elsif !nested_scope_boundary?(current, included_blocks)
            stack.concat(current.compact_child_nodes)
          end
        end
        bodies
      end

      def nested_scope_boundary?(node, included_blocks)
        case node
        when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode, Prism::LambdaNode
          true
        when Prism::BlockNode
          !included_blocks&.include?(node)
        else
          false
        end
      end

      def collect_response_calls(method_body, targets)
        stack = [method_body] #: Array[Prism::Node]
        while (current = stack.pop)
          next if current.is_a?(Prism::DefNode) || current.is_a?(Prism::SingletonClassNode)

          targets.add(current) if current.is_a?(Prism::CallNode) && target_response_call?(current)
          stack.concat(current.compact_child_nodes)
        end
      end

      def target_response_call?(call)
        receiver = call.receiver
        return false unless receiver.nil? || receiver.is_a?(Prism::SelfNode)

        call.name == HEAD_CALL || STATUS_OPTION_CALLS.include?(call.name)
      end

      def mutate_response_call(call)
        args = call.arguments&.arguments
        return [] if args.nil?
        return mutate_head_arguments(args) if call.name == HEAD_CALL

        mutate_status_hash(unwrap_parentheses(args.last))
      end

      def mutate_head_arguments(args)
        first = unwrap_parentheses(args.fetch(0))
        if args.size == 1
          mutate_head_single_argument(first)
        elsif args.size == 2
          mutate_head_pair_arguments(first, unwrap_parentheses(args.fetch(1)))
        else
          []
        end
      end

      def mutate_head_single_argument(first)
        return mutate_status_symbol(first) if first.is_a?(Prism::SymbolNode)

        mutate_status_hash(first)
      end

      def mutate_head_pair_arguments(first, second)
        return [] unless second.is_a?(Prism::KeywordHashNode) || second.is_a?(Prism::HashNode)
        return mutate_status_symbol(first) if first.is_a?(Prism::SymbolNode)

        first.is_a?(Prism::NilNode) ? mutate_status_hash(second) : []
      end

      def mutate_status_hash(node)
        return [] unless node.is_a?(Prism::KeywordHashNode) || node.is_a?(Prism::HashNode)

        mutations = [] #: Array[[Prism::Location, String]]
        node.elements.each do |element|
          next unless element.is_a?(Prism::AssocNode)

          key = element.key
          next unless key.is_a?(Prism::SymbolNode) && key.unescaped == STATUS_KEY

          value = unwrap_parentheses(element.value)
          mutations.concat(mutate_status_symbol(value)) if value.is_a?(Prism::SymbolNode)
        end
        mutations
      end

      def mutate_status_symbol(symbol_node)
        target = STATUS_REPLACEMENTS[symbol_node.unescaped]
        return [] unless target

        opening = symbol_node.opening_loc
        return [] if opening.nil? # rbymtnts:disable conditional -- Steep type narrowing (value SymbolNode always has opening_loc)

        [[symbol_node.location, "#{opening.slice}#{target}#{symbol_node.closing_loc&.slice}"]]
      end

      def unwrap_parentheses(node)
        while node.is_a?(Prism::ParenthesesNode)
          body = node.body
          return node unless body.is_a?(Prism::StatementsNode) && body.body.size == 1

          node = body.body.first # rbymtnts:disable method_call -- size == 1 makes first and last identical
        end
        node
      end
    end
  end
end
