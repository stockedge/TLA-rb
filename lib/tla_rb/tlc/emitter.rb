# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'

module TlaRb
  module Tlc
    # Emits a finite-state TLA+ module from the validated, typed Core IR.
    # No source text is evaluated or rewritten here.
    class Emitter
      Artifact = Struct.new(:tla_path, :cfg_path, :map_path, :sha256, keyword_init: true)

      def emit(model:, out_dir:)
        @model = model
        @fields = model.fields
        @labels = model.labels
        @actions_by_id = model.actions.to_h { |action| [action.id, action] }
        @name = safe_module_name(model.program.class_name)
        FileUtils.mkdir_p(out_dir)
        tla = module_text
        cfg = "INIT Init\nNEXT Next\n"
        map = {
          'schema_version' => 1,
          'module' => @name,
          'source_sha256' => model.source_sha256,
          'fields' => @fields.map { |f| { 'id' => f.id, 'name' => f.name, 'var' => var(f.id) } },
          'labels' => @labels.map { |l| { 'id' => l.id, 'action_id' => l.action_id, 'action' => l.action_name, 'args' => l.args } },
          'invariants' => model.invariants.map { |i| { 'id' => i.id, 'name' => i.name } },
          'step_rules' => model.step_rules.map { |r| { 'id' => r.id, 'name' => r.name, 'action_id' => r.action_id } }
        }
        paths = {
          tla: File.join(out_dir, "#{@name}.tla"),
          cfg: File.join(out_dir, "#{@name}.cfg"),
          map: File.join(out_dir, 'map.json')
        }
        File.write(paths[:tla], tla, mode: 'wb')
        File.write(paths[:cfg], cfg, mode: 'wb')
        File.write(paths[:map], JSON.pretty_generate(map) + "\n", mode: 'wb')
        Artifact.new(tla_path: paths[:tla], cfg_path: paths[:cfg], map_path: paths[:map], sha256: Digest::SHA256.hexdigest(tla))
      end

      private

      def module_text
        vars = (@fields.map { |f| var(f.id) } + %w[src tag bad inv rules]).join(', ')
        lines = ["---- MODULE #{@name} ----", 'EXTENDS Integers, TLC', "VARIABLES #{vars}"]
        lines << "Init == /\\ #{initial_values.join("\n        /\\ ")}"
        @labels.each do |label|
          lines << action_operator(label)
        end
        nexts = @labels.map { |l| "Apply#{l.id}" }.join(' \\/ ')
        lines << "Next == IF bad THEN UNCHANGED <<#{vars}>> ELSE (#{nexts.empty? ? 'FALSE' : nexts})"
        lines << 'TypeOK == ' + type_ok
        lines << '===='
        lines.join("\n") + "\n"
      end

      def initial_values
        state = @fields.map { |f| "#{var(f.id)} = #{literal(f.initial)}" }
        env = @fields.to_h { |f| [f.name, var(f.id)] }
        initial_bad = bool_or(@model.invariants.map { |item| bad_expression(item.expr, env) })
        state.concat(["src = #{tuple(@fields.map { |f| literal(f.initial) })}", 'tag = 0', "bad = #{initial_bad}", "inv = #{invariant_vector}", 'rules = <<>>'])
        state
      end

      def action_operator(label)
        action = @actions_by_id.fetch(label.action_id)
        env = @fields.to_h { |f| [f.name, var(f.id)] }
        action.parameters.zip(label.args).each { |p, value| env[p.name] = literal(value) }
        bad_parts = action.body.map { |stmt| emit_statement(stmt, env) }
        assignments = @fields.map { |f| "#{var(f.id)}' = #{env.fetch(f.name)}" }
        inv_expr = vector_for(@model.invariants) { |item| expression(item.expr, env) }
        inv_bad = @model.invariants.map { |item| bad_expression(item.expr, env) }
        rule_expr, rule_bad = rules_for(label, env)
        bad_value = bool_or(bad_parts + inv_bad + rule_bad)
        assignments.concat([
          "src' = #{tuple(@fields.map { |f| var(f.id) })}",
          "tag' = #{label.id}",
          "bad' = (#{bad_value})",
          "inv' = #{inv_expr}",
          "rules' = #{rule_expr}"
        ])
        body = assignments.join("\n    /\\ ")
        prefix = ''
        "Apply#{label.id} ==\n  /\\ #{prefix}#{body}"
      end

      def emit_statement(node, env)
        case node
        when TlaRb::Core::Assign
          bad = bad_expression(node.expr, env)
          env[node.name] = expression(node.expr, env)
          field = @fields.find { |item| item.name == node.name }
          bool_or([bad, "~((#{env.fetch(node.name)}) \\in #{set(field.domain)})"])
        when TlaRb::Core::If
          condition = expression(node.condition, env)
          condition_bad = bad_expression(node.condition, env)
          then_env = env.dup
          else_env = env.dup
          then_bad = node.then_body.map { |s| emit_statement(s, then_env) }
          else_bad = node.else_body.map { |s| emit_statement(s, else_env) }
          env.keys.each { |k| env[k] = "(IF #{condition} THEN #{then_env[k]} ELSE #{else_env[k]})" }
          bool_or([condition_bad, "(IF #{condition} THEN #{bool_or(then_bad)} ELSE #{bool_or(else_bad)})"])
        else
          raise TlaRb::Unsupported, "TLC emitter does not support #{node.class}"
        end
      end

      def expression(node, env)
        case node
        when TlaRb::Core::Literal then literal(node.value)
        when TlaRb::Core::Ref then "(#{env.fetch(node.name)})"
        when TlaRb::Core::Unary
          node.op.to_sym == :! ? "~(#{expression(node.expr, env)})" : raise(TlaRb::Unsupported, "unsupported unary operator #{node.op}")
        when TlaRb::Core::Binary
          left = expression(node.left, env)
          right = expression(node.right, env)
          op = { :+ => '+', :- => '-', :== => '=', :!= => '/=', :< => '<', :<= => '<=', :> => '>', :>= => '>=', :and => '/\\', :or => '\\/' }.fetch(node.op.to_sym) { raise TlaRb::Unsupported, "unsupported binary operator #{node.op}" }
          if node.op.to_sym == :and
            "(IF #{left} THEN #{right} ELSE FALSE)"
          elsif node.op.to_sym == :or
            "(IF #{left} THEN TRUE ELSE #{right})"
          else
            "(#{left} #{op} #{right})"
          end
        else
          raise TlaRb::Unsupported, "TLC emitter does not support expression #{node.class}"
        end
      end

      def type_ok
        @fields.map { |f| "#{var(f.id)} \\in #{set(f.domain)}" }.join(' /\\ ')
      end

      def bad_expression(node, env)
        case node
        when TlaRb::Core::Literal, TlaRb::Core::Ref
          'FALSE'
        when TlaRb::Core::Unary
          bad_expression(node.expr, env)
        when TlaRb::Core::Binary
          left = expression(node.left, env)
          right = expression(node.right, env)
          left_bad = bad_expression(node.left, env)
          right_bad = bad_expression(node.right, env)
          case node.op.to_sym
          when :+
            bool_or([left_bad, right_bad, "(#{left} + #{right} < -1000000)", "(#{left} + #{right} > 1000000)"])
          when :-
            bool_or([left_bad, right_bad, "(#{left} - #{right} < -1000000)", "(#{left} - #{right} > 1000000)"])
          when :and
            bool_or([left_bad, "(IF #{left} THEN #{right_bad} ELSE FALSE)"])
          when :or
            bool_or([left_bad, "(IF #{left} THEN FALSE ELSE #{right_bad})"])
          else
            bool_or([left_bad, right_bad])
          end
        else
          raise TlaRb::Unsupported, "TLC emitter does not support expression #{node.class}"
        end
      end

      def invariant_vector
        vector_for(@model.invariants) { |item| expression(item.expr, @fields.to_h { |f| [f.name, var(f.id)] }) }
      end

      def vector_for(items)
        return '<<>>' if items.empty?
        '<<' + items.map { |item| yield item }.join(', ') + '>>'
      end

      def rules_for(label, after_env)
        applicable = @model.step_rules.select { |rule| rule.action_id == label.action_id }
        return ['<<>>', []] if applicable.empty?
        bad = []
        values = applicable.map do |rule|
          env = after_env.dup
          rule.parameters.first(rule.before_ids.length).zip(rule.before_ids).each do |parameter, field_id|
            env[parameter.name] = var(field_id)
          end
          action = @actions_by_id.fetch(rule.action_id)
          rule.parameters.drop(rule.before_ids.length).zip(label.args).each do |parameter, value|
            env[parameter.name] = literal(value)
          end
          bad << bad_expression(rule.expr, env)
          expression(rule.expr, env)
        end
        ["<<#{values.join(', ')}>>", bad]
      end

      def var(id) = "v#{id}"
      def tuple(values) = "<<#{values.join(', ')}>>"
      def literal(value) = value == true ? 'TRUE' : value == false ? 'FALSE' : value.to_s
      def set(values) = "{#{values.map { |v| literal(v) }.join(', ')}}"
      def bool_or(items)
        active = items.reject { |item| item == 'FALSE' || item.nil? || item.empty? }
        return 'FALSE' if active.empty?
        active.uniq.map { |item| "(#{item})" }.join(' \\/ ')
      end
      def safe_module_name(value)
        value.to_s.gsub(/[^A-Za-z0-9_]/, '_').then { |v| v.match?(/\A[A-Za-z]/) ? v : "Model_#{v}" }
      end
    end
  end
end
