# frozen_string_literal: true

require 'json'
require 'digest'
require 'prism'
require 'set'

module TlaRb
  module Core
    Span = Struct.new(:file, :start_byte, :end_byte, :line, :column, :end_line, :end_column, keyword_init: true)
    Parameter = Struct.new(:id, :name, :type, :span, keyword_init: true)
    Field = Struct.new(:id, :name, :type, :domain, :initial, :span, keyword_init: true)
    Action = Struct.new(:id, :name, :parameters, :body, :span, keyword_init: true)
    Assign = Struct.new(:name, :expr, :span, keyword_init: true)
    If = Struct.new(:condition, :then_body, :else_body, :span, keyword_init: true)
    Ref = Struct.new(:name, :type, :span, keyword_init: true)
    Literal = Struct.new(:value, :type, :span, keyword_init: true)
    Unary = Struct.new(:op, :expr, :type, :span, keyword_init: true)
    Binary = Struct.new(:op, :left, :right, :type, :span, keyword_init: true)
    Invariant = Struct.new(:id, :name, :expr, :span, keyword_init: true)
    StepRule = Struct.new(:id, :name, :action_id, :before_ids, :parameters, :expr, :span, keyword_init: true)
    Program = Struct.new(:source_path, :source_bytes, :class_name, :fields, :actions, :invariants, :step_rules, :span, keyword_init: true)
    Label = Struct.new(:id, :action_id, :action_name, :args, keyword_init: true)
    StateRecord = Struct.new(:id, :values, :invariants, keyword_init: true)
    EdgeRecord = Struct.new(:src, :label_id, :action_name, :args, :dst, :step_rule_values, keyword_init: true)
    Violation = Struct.new(:kind, :property_id, :property_name, :edge, :state, :path, :value, keyword_init: true)
    Graph = Struct.new(:states, :edges, :violations, :complete, :counts, :initial_state, :reason, keyword_init: true)
    Model = Struct.new(:config, :config_path, :source_path, :source_bytes, :program, :labels, keyword_init: true) do
      def fields = program.fields
      def actions = program.actions
      def invariants = program.invariants
      def step_rules = program.step_rules
      def initial_state = fields.to_h { |f| [f.name, f.initial] }
      def source_sha256 = Digest::SHA256.hexdigest(source_bytes)
    end

    DOMAIN_MIN = -1_000_000
    DOMAIN_MAX = 1_000_000
    CONFIG_KEYS = %w[version source class state actions invariants step_rules].freeze

    class DuplicateKeyScanner
      class Duplicate < StandardError
        attr_reader :key, :offset
        def initialize(key, offset)
          @key, @offset = key, offset
          super("duplicate JSON key #{key.inspect}")
        end
      end
      ScanAbort = Class.new(StandardError)

      def initialize(source)
        @source = source
        @index = 0
      end

      def find
        parse_value
        skip_space
        raise ScanAbort unless @index == @source.bytesize
        nil
      rescue Duplicate => e
        e
      rescue StandardError
        nil
      end

      private
      def skip_space
        @index += 1 while @index < @source.bytesize && [0x20, 0x09, 0x0a, 0x0d].include?(@source.getbyte(@index))
      end

      def parse_value
        skip_space
        case @source.getbyte(@index)
        when 0x7b then parse_object
        when 0x5b then parse_array
        when 0x22 then read_string
        when 0x74 then consume_word('true')
        when 0x66 then consume_word('false')
        when 0x6e then consume_word('null')
        else parse_number
        end
      end

      def parse_object
        @index += 1
        skip_space
        if @source.getbyte(@index) == 0x7d
          @index += 1
          return
        end
        seen = {}
        loop do
          skip_space
          raise ScanAbort unless @source.getbyte(@index) == 0x22
          key_offset = @index
          raw_key = read_string
          key = JSON.parse(raw_key)
          raise Duplicate.new(key, key_offset) if seen.key?(key)
          seen[key] = true
          skip_space
          raise ScanAbort unless @source.getbyte(@index) == 0x3a
          @index += 1
          parse_value
          skip_space
          case @source.getbyte(@index)
          when 0x2c then @index += 1
          when 0x7d then @index += 1; break
          else raise ScanAbort
          end
        end
      end

      def parse_array
        @index += 1
        skip_space
        if @source.getbyte(@index) == 0x5d
          @index += 1
          return
        end
        loop do
          parse_value
          skip_space
          case @source.getbyte(@index)
          when 0x2c then @index += 1
          when 0x5d then @index += 1; break
          else raise ScanAbort
          end
        end
      end

      def read_string
        start = @index
        @index += 1
        escaped = false
        while @index < @source.bytesize
          byte = @source.getbyte(@index)
          @index += 1
          if escaped
            escaped = false
          elsif byte == 0x5c
            escaped = true
          elsif byte == 0x22
            return @source.byteslice(start, @index - start)
          end
        end
        raise ScanAbort
      end

      def consume_word(word)
        raise ScanAbort unless @source.byteslice(@index, word.bytesize) == word
        @index += word.bytesize
      end

      def parse_number
        tail = @source.byteslice(@index..)
        match = /\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/.match(tail)
        raise ScanAbort unless match
        @index += match[0].bytesize
      end
    end

    class Builder
      attr_reader :program
      def initialize(path, bytes, config)
        @path, @bytes, @config = path, bytes, config
        @errors = []
        @field_by_name = {}
        @program = nil
      end

      def build
        unless @bytes.dup.force_encoding(Encoding::UTF_8).valid_encoding?
          raise TlaRb::Invalid.new('Ruby source must be UTF-8', diagnostics: [{ code: 'encoding', message: 'Ruby source must be UTF-8', path: @path, line: 1, column: 1 }])
        end
        parsed = Prism.parse(@bytes, filepath: @path)
        unless parsed.success?
          err = parsed.errors.first
          raise TlaRb::Invalid.new('Ruby syntax error', diagnostics: [diag('syntax_error', err.message, err.location)])
        end
        root = parsed.value
        klass = one_class(root)
        class_name = @config.fetch('class')
        if klass.constant_path&.slice == class_name
          # ok
        else
          unsupported('class_mismatch', "expected exactly class #{class_name}", klass.location)
        end
        unsupported('inheritance', 'class inheritance is not supported', klass.location) if klass.superclass
        body = statements(klass.body)
        methods = {}
        body.each do |node|
          unless node.is_a?(Prism::DefNode)
            unsupported('top_level_statement', 'only method definitions are allowed in the class', node.location)
          end
          unsupported('singleton_method', 'singleton methods are not supported', node.location) if node.receiver
          name = node.name.to_s
          if name != 'initialize' && (Object.instance_methods.include?(name.to_sym) || Object.private_instance_methods.include?(name.to_sym) || Kernel.private_instance_methods.include?(name.to_sym))
            unsupported('method_override', "overriding existing method #{name} is not supported", node.location)
          end
          unsupported('duplicate_method', "method #{name} is defined more than once", node.location) if methods.key?(name)
          methods[name] = node
        end
        parse_fields(methods.delete('initialize'))
        parse_registrations(methods)
      end

      private
      def one_class(root)
        nodes = statements(root.is_a?(Prism::ProgramNode) ? root.statements : root)
        unless nodes.length == 1 && nodes.first.is_a?(Prism::ClassNode)
          node = nodes.find { |n| !n.is_a?(Prism::ClassNode) } || nodes.first
          unsupported('program_shape', 'source must contain exactly one class and no top-level statements', node&.location)
        end
        nodes.first
      end
      def statements(node)
        return [] unless node
        node.is_a?(Prism::StatementsNode) ? node.body : [node]
      end
      def span(loc)
        return nil unless loc
        sl = loc.start_line; el = loc.end_line
        Span.new(file: @path, start_byte: loc.start_offset + 1, end_byte: loc.end_offset + 1,
                 line: sl, column: loc.start_column + 1, end_line: el, end_column: loc.end_column + 1)
      end
      def diag(code, message, loc)
        s = span(loc)
        { code: code, message: message, path: @path, line: s&.line, column: s&.column }
      end
      def unsupported(code, message, loc)
        raise TlaRb::Unsupported.new(message, diagnostics: [diag(code, message, loc)])
      end
      def invalid(code, message, loc = nil)
        raise TlaRb::Invalid.new(message, diagnostics: [diag(code, message, loc)])
      end
      def lit(node)
        return node.value if node.is_a?(Prism::IntegerNode) || node.is_a?(Prism::TrueNode) || node.is_a?(Prism::FalseNode)
        nil
      end
      def parse_fields(init)
        invalid('missing_initialize', 'initialize is required') unless init
        invalid('initialize_parameters', 'initialize must have no parameters', init.location) unless parameters(init).empty?
        stmts = statements(init.body)
        names = []
        values = {}
        stmts.each do |n|
          unless n.is_a?(Prism::InstanceVariableWriteNode)
            unsupported('initialize_statement', 'initialize allows only instance-variable literal assignments', n.location)
          end
          name = n.name.to_s
          invalid('duplicate_field', "#{name} is assigned more than once", n.location) if values.key?(name)
          v = literal_value(n.value)
          invalid('initial_literal', 'initial values must be Boolean or integer literals', n.value.location) if v.nil?
          invalid('integer_range', 'integer literal is outside the supported range', n.value.location) if v.is_a?(Integer) && !v.between?(DOMAIN_MIN, DOMAIN_MAX)
          names << name; values[name] = v
        end
        state = @config.fetch('state')
        invalid('empty_state', 'state must declare at least one instance variable') unless state.is_a?(Hash) && !state.empty?
        invalid('field_set', 'initialize assignments must exactly match state keys', init.location) unless values.keys.sort == state.keys.sort
        invalid('field_name', 'state names must be instance variables such as @left') unless state.keys.all? { |n| n.is_a?(String) && /\A@[a-z][A-Za-z0-9_]*\z/.match?(n) }
        @fields = state.keys.sort.each_with_index.map do |name, i|
          domain = state[name]
          unless domain.is_a?(Array) && !domain.empty?
            invalid('domain', "domain for #{name} must be a non-empty array")
          end
          invalid('duplicate_domain_value', "domain for #{name} has duplicate values") unless domain.uniq.length == domain.length
          kinds = domain.map { |x| x == true || x == false ? :boolean : (x.is_a?(Integer) ? :integer : nil) }.uniq
          invalid('domain_type', "domain for #{name} must contain only booleans or only integers") if kinds.length != 1 || kinds.first.nil?
          invalid('domain_range', "domain for #{name} contains an out-of-range integer") if kinds.first == :integer && domain.any? { |x| !x.between?(DOMAIN_MIN, DOMAIN_MAX) }
          type = kinds.first
          invalid('initial_outside_domain', "initial value for #{name} is outside its domain") unless domain.include?(values[name])
          f = Field.new(id: i + 1, name: name, type: type, domain: domain.freeze, initial: values[name], span: span(init.location))
          @field_by_name[name] = f
          f
        end
      end
      def literal_value(n)
        return n.value if n.is_a?(Prism::IntegerNode)
        return true if n.is_a?(Prism::TrueNode)
        return false if n.is_a?(Prism::FalseNode)
        if n.is_a?(Prism::UnaryNode) && n.operator == :-@ && n.receiver.is_a?(Prism::IntegerNode)
          return -n.receiver.value
        end
        nil
      end
      def parse_registrations(methods)
        actions_cfg = @config.fetch('actions')
        inv_cfg = @config.fetch('invariants')
        rules_cfg = @config.fetch('step_rules', [])
        invalid('actions', 'actions must be a non-empty object') unless actions_cfg.is_a?(Hash) && !actions_cfg.empty?
        invalid('invariants', 'invariants must be an array') unless inv_cfg.is_a?(Array)
        invalid('step_rules', 'step_rules must be an array') unless rules_cfg.is_a?(Array)
        names = actions_cfg.keys + inv_cfg + rules_cfg.map { |r| r.is_a?(Hash) ? r['method'] : nil }
        invalid('duplicate_registration', 'method registrations must be unique') unless names.compact.uniq.length == names.compact.length
        registered = names.compact
        invalid('unregistered_method', "unregistered methods: #{(methods.keys - registered).join(', ')}") unless methods.keys.sort == registered.sort
        actions = actions_cfg.keys.sort.each_with_index.map do |name, i|
          invalid('action_name', "invalid action method name #{name.inspect}") unless name.is_a?(String) && /\A[a-z][A-Za-z0-9_]*\z/.match?(name)
          node = methods.fetch(name) { invalid('undefined_method', "action method #{name} is not defined") }
          ps = parameters(node)
          input = actions_cfg[name]
          invalid('action_inputs', "inputs for #{name} must be an object") unless input.is_a?(Hash)
          invalid('parameter_set', "parameter keys for #{name} do not match method signature") unless ps.map(&:name).sort == input.keys.sort
          ps.each do |p|
            arr = input.fetch(p.name)
            invalid('input_domain', "inputs for #{name}.#{p.name} must be a non-empty array") unless arr.is_a?(Array) && !arr.empty?
            invalid('duplicate_input', "inputs for #{name}.#{p.name} contain duplicates") unless arr.uniq.length == arr.length
            type = infer_domain_type(arr, "#{name}.#{p.name}")
            p.type = type
          end
          env = @fields.to_h { |f| [f.name, f.type] }.merge(ps.to_h { |p| [p.name, p.type] })
          Action.new(id: i + 1, name: name, parameters: ps, body: parse_body(node.body, env), span: span(node.location))
        end
        invalid('no_properties', 'at least one invariant or step_rule is required') if inv_cfg.empty? && rules_cfg.empty?
        invariants = inv_cfg.each_with_index.map do |name, i|
          invalid('invariant_name', 'invariant names must be ?-suffixed ASCII method names') unless name.is_a?(String) && /\A[a-z][A-Za-z0-9_]*\?\z/.match?(name)
          node = methods.fetch(name) { invalid('undefined_method', "invariant #{name} is not defined") }
          invalid('invariant_parameters', "#{name} must have no parameters", node.location) unless parameters(node).empty?
          env = @fields.to_h { |f| [f.name, f.type] }
          expr = parse_expr(single_expr(node), env)
          invalid('invariant_type', "#{name} must return Boolean", node.location) unless expr.type == :boolean
          Invariant.new(id: i + 1, name: name, expr: expr, span: span(node.location))
        end
        rules = rules_cfg.each_with_index.map do |r, i|
          invalid('rule_shape', 'each step_rule must be an object') unless r.is_a?(Hash) && (r.keys - %w[method action before]).empty?
          method = r['method']; action_name = r['action']; before = r['before']
          invalid('rule_name', 'step rule method names must end in ?') unless method.is_a?(String) && /\A[a-z][A-Za-z0-9_]*\?\z/.match?(method)
          action = actions.find { |a| a.name == action_name }
          invalid('rule_action', "unknown action #{action_name}") unless action
          invalid('rule_before', 'before must be an array of declared field names') unless before.is_a?(Array) && before.all? { |x| x.is_a?(String) && @field_by_name.key?(x) }
          invalid('rule_before_duplicate', 'before values must be unique') unless before.uniq.length == before.length
          node = methods.fetch(method) { invalid('undefined_method', "step rule #{method} is not defined") }
          ps = parameters(node)
          expected_types = before.map { |n| @field_by_name.fetch(n).type } + action.parameters.map(&:type)
          invalid('rule_arity', "#{method} parameter count must match before plus action parameters", node.location) unless ps.length == expected_types.length
          ps.zip(expected_types).each { |p,t| p.type = t }
          env = @fields.to_h { |f| [f.name, f.type] }.merge(ps.to_h { |p| [p.name, p.type] })
          expr = parse_expr(single_expr(node), env)
          unsupported('rule_type', "#{method} must return Boolean", node.location) unless expr.type == :boolean
          StepRule.new(id: i + 1, name: method, action_id: action.id, before_ids: before.map { |n| @field_by_name.fetch(n).id }, parameters: ps, expr: expr, span: span(node.location))
        end
        Program.new(source_path: @path, source_bytes: @bytes, class_name: @config['class'], fields: @fields, actions: actions, invariants: invariants, step_rules: rules, span: nil)
      end
      def infer_domain_type(arr, label)
        types = arr.map { |v| v == true || v == false ? :boolean : (v.is_a?(Integer) ? :integer : nil) }.uniq
        invalid('input_domain', "#{label} must be all booleans or all integers") if types.length != 1 || types.first.nil?
        invalid('input_range', "#{label} has integer outside supported range") if types.first == :integer && arr.any? { |v| !v.between?(DOMAIN_MIN, DOMAIN_MAX) }
        types.first
      end
      def parameters(defn)
        ps = defn.parameters
        return [] unless ps
        unless ps.optionals.empty? && ps.rest.nil? && ps.posts.empty? && ps.keywords.empty? && ps.keyword_rest.nil? && ps.block.nil?
          unsupported('parameters', 'only required positional parameters are supported', ps.location)
        end
        ps.requireds.each_with_index.map do |p,i|
          invalid('parameter_shape', 'parameters must be simple names', p.location) unless p.is_a?(Prism::RequiredParameterNode)
          unsupported('parameter_name', 'parameter names must be ASCII identifiers', p.location) unless /\A[a-z][A-Za-z0-9_]*\z/.match?(p.name.to_s)
          Parameter.new(id: i + 1, name: p.name.to_s, type: nil, span: span(p.location))
        end
      end
      def single_expr(node)
        body = statements(node.body)
        unsupported('method_body', 'property method must contain exactly one pure expression', node.location) unless body.length == 1
        body.first
      end
      def parse_body(body, env)
        statements(body).map do |n|
          case n
          when Prism::InstanceVariableWriteNode
            f = @field_by_name[n.name.to_s] or unsupported('unknown_field', "unknown state field @#{n.name}", n.location)
            expr = parse_expr(n.value, env)
            unsupported('assignment_type', "assignment to #{f.name} has wrong type", n.location) unless expr.type == f.type
            Assign.new(name: f.name, expr: expr, span: span(n.location))
          when Prism::IfNode
            source_slice = @bytes.byteslice(n.location.start_offset, n.location.length).to_s.lstrip
            unsupported('unless_or_modifier', 'unless and modifier conditionals are not supported', n.location) unless source_slice.match?(/\Aif(?:\s|\()/)
            unsupported('elsif', 'elsif is not supported', n.subsequent.location) if n.subsequent.is_a?(Prism::IfNode)
            cond = parse_expr(n.predicate, env)
            unsupported('condition_type', 'if condition must be Boolean', n.predicate.location) unless cond.type == :boolean
            If.new(condition: cond, then_body: parse_body(n.statements, env.dup), else_body: parse_body(n.subsequent&.statements, env.dup), span: span(n.location))
          else
            unsupported('statement', "unsupported statement #{n.class}", n.location)
          end
        end
      end
      def parse_expr(n, env)
        case n
        when Prism::IntegerNode
          unsupported('integer_range', 'integer literal is outside the supported range', n.location) unless n.value.between?(DOMAIN_MIN, DOMAIN_MAX)
          Literal.new(value: n.value, type: :integer, span: span(n.location))
        when Prism::TrueNode then Literal.new(value: true, type: :boolean, span: span(n.location))
        when Prism::FalseNode then Literal.new(value: false, type: :boolean, span: span(n.location))
        when Prism::ParenthesesNode
          body = statements(n.body); unsupported('parentheses', 'parentheses must contain one expression', n.location) unless body.length == 1
          parse_expr(body.first, env)
        when Prism::InstanceVariableReadNode
          name = n.name.to_s; type = @field_by_name[name]&.type or unsupported('unknown_field', "unknown field #{name}", n.location)
          Ref.new(name: name, type: type, span: span(n.location))
        when Prism::LocalVariableReadNode
          type = env[n.name.to_s] or unsupported('unknown_local', "unknown local #{n.name}", n.location)
          Ref.new(name: n.name.to_s, type: type, span: span(n.location))
        when Prism::AndNode, Prism::OrNode
          left = parse_expr(n.left, env)
          right = parse_expr(n.right, env)
          unsupported('logical_type', 'logical operands must be Boolean', n.location) unless left.type == :boolean && right.type == :boolean
          Binary.new(op: n.is_a?(Prism::AndNode) ? :and : :or, left: left, right: right, type: :boolean, span: span(n.location))
        when Prism::CallNode
          parse_call(n, env)
        else
          unsupported('expression', "unsupported expression #{n.class}", n.location)
        end
      end
      def parse_call(n, env)
        op = n.name.to_s
        if n.receiver.nil? && n.arguments.nil? && n.block.nil?
          name = n.name.to_s
          type = env[name] or unsupported('unknown_local', "unknown local or call #{name}", n.location)
          return Ref.new(name: name, type: type, span: span(n.location))
        end
        if op == '!' && n.receiver && n.arguments.nil? && n.block.nil?
          x = parse_expr(n.receiver, env)
          unsupported('not_type', '! requires Boolean', n.location) unless x.type == :boolean
          return Unary.new(op: :!, expr: x, type: :boolean, span: span(n.location))
        end
        allowed = %w[+ - == != < <= > >= && and || or]
        unsupported('call', 'calls and receivers are not supported', n.location) unless n.receiver && n.arguments&.arguments&.length == 1 && n.block.nil? && allowed.include?(op)
        left = parse_expr(n.receiver, env)
        right = parse_expr(n.arguments.arguments.first, env)
        if %w[&& and || or].include?(op)
          unsupported('logical_type', 'logical operands must be Boolean', n.location) unless left.type == :boolean && right.type == :boolean
          return Binary.new(op: (%w[&& and].include?(op) ? :and : :or), left: left, right: right, type: :boolean, span: span(n.location))
        end
        if %w[+ -].include?(op)
          unsupported('arithmetic_type', "#{op} requires integers", n.location) unless left.type == :integer && right.type == :integer
          return Binary.new(op: op.to_sym, left: left, right: right, type: :integer, span: span(n.location))
        end
        if %w[== !=].include?(op)
          unsupported('equality_type', 'equality operands must have the same type', n.location) unless left.type == right.type
          return Binary.new(op: op.to_sym, left: left, right: right, type: :boolean, span: span(n.location))
        end
        unsupported('comparison_type', 'ordering comparisons require integers', n.location) unless left.type == :integer && right.type == :integer
        Binary.new(op: op.to_sym, left: left, right: right, type: :boolean, span: span(n.location))
      end
    end

    def self.load(config_path)
      config_path = File.expand_path(config_path)
      config_bytes = File.binread(config_path)
      duplicate = DuplicateKeyScanner.new(config_bytes).find
      if duplicate
        prefix = config_bytes.byteslice(0, duplicate.offset).to_s
        line = prefix.count("\n") + 1
        column = duplicate.offset - (prefix.rindex("\n") || -1)
        message = "duplicate JSON key #{duplicate.key.inspect}"
        raise TlaRb::Invalid.new(message, diagnostics: [{ code: 'duplicate_key', message: message, path: config_path, line: line, column: column }])
      end
      begin
        config = JSON.parse(config_bytes)
      rescue JSON::ParserError => e
        code = e.message.include?('duplicate key') ? 'duplicate_key' : 'json'
        raise TlaRb::Invalid.new("invalid JSON: #{e.message}", diagnostics: [{ code: code, message: e.message, path: config_path, line: nil, column: nil }])
      end
      raise TlaRb::Invalid, 'configuration must be an object' unless config.is_a?(Hash)
      unknown = config.keys - CONFIG_KEYS
      raise TlaRb::Invalid, "unknown configuration keys: #{unknown.join(', ')}" unless unknown.empty?
      raise TlaRb::Invalid, 'version must be 1' unless config['version'] == 1
      %w[source class state actions invariants].each { |k| raise TlaRb::Invalid, "missing configuration key #{k}" unless config.key?(k) }
      unless config['source'].is_a?(String) && config['class'].is_a?(String) && /\A[A-Z][A-Za-z0-9]*\z/.match?(config['class'])
        raise TlaRb::Invalid, 'source and class must be valid strings; class must be a simple constant name'
      end
      source_path = File.expand_path(config['source'], File.dirname(config_path))
      bytes = File.binread(source_path)
      program = Builder.new(source_path, bytes, config).build
      action_inputs = config.fetch('actions')
      labels = []
      program.actions.each do |action|
        domains = action.parameters.map { |p| action_inputs.fetch(action.name).fetch(p.name) }
        products = domains.empty? ? [[]] : domains.reduce([[]]) { |acc, vals| acc.flat_map { |prefix| vals.map { |v| prefix + [v] } } }
        products.each { |args| labels << Label.new(id: labels.length + 1, action_id: action.id, action_name: action.name, args: args.freeze) }
      end
      Model.new(config: config, config_path: config_path, source_path: source_path, source_bytes: bytes, program: program, labels: labels.freeze)
    end
  end
end

require_relative 'core/interpreter'
require_relative 'core/ruby_runner'
