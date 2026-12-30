# frozen_string_literal: true

module TlaRb
  module Core
    class BoundaryError < StandardError
      attr_reader :span, :value
      def initialize(span, value)
        @span, @value = span, value
        super("arithmetic value #{value} is outside #{DOMAIN_MIN}..#{DOMAIN_MAX}")
      end
    end

    module Interpreter
      module_function

      def expression(node, state:, locals: {})
        case node
        when Literal then node.value
        when Ref
          node.name.start_with?('@') ? state.fetch(node.name) : locals.fetch(node.name)
        when Unary then !expression(node.expr, state: state, locals: locals)
        when Binary
          left = expression(node.left, state: state, locals: locals)
          case node.op
          when :and
            return false unless left
            !!expression(node.right, state: state, locals: locals)
          when :or
            return true if left
            !!expression(node.right, state: state, locals: locals)
          else
            right = expression(node.right, state: state, locals: locals)
            case node.op
            when :+ then checked(left + right, node.span)
            when :- then checked(left - right, node.span)
            when :== then left == right
            when :!= then left != right
            when :< then left < right
            when :<= then left <= right
            when :> then left > right
            when :>= then left >= right
            else raise "unknown IR operation #{node.op}"
            end
          end
        else raise "unknown IR expression #{node.class}"
        end
      end

      def transition(program, state, action, args)
        locals = action.parameters.zip(args).to_h { |p, v| [p.name, v] }
        env = state.dup
        execute(action.body, env, locals)
        env
      end

      def execute(body, env, locals)
        body.each do |stmt|
          case stmt
          when Assign then env[stmt.name] = expression(stmt.expr, state: env, locals: locals)
          when If
            chosen = expression(stmt.condition, state: env, locals: locals) ? stmt.then_body : stmt.else_body
            execute(chosen, env, locals)
          else raise "unknown IR statement #{stmt.class}"
          end
        end
        env
      end

      def check_invariant(invariant, state)
        expression(invariant.expr, state: state)
      end

      def check_rule(rule, parent, args, child, fields:)
        return nil unless rule
        by_id = fields.to_h { |field| [field.id, field.name] }
        before = rule.before_ids.map { |id| parent.fetch(by_id.fetch(id)) }
        action_args = args
        locals = rule.parameters.zip(before + action_args).to_h { |p, v| [p.name, v] }
        expression(rule.expr, state: child, locals: locals)
      end

      def checked(value, span)
        raise BoundaryError.new(span, value) unless value.between?(DOMAIN_MIN, DOMAIN_MAX)
        value
      end
      private_class_method :checked
    end
  end
end
