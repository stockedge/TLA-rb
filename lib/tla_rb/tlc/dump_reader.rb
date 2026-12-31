# frozen_string_literal: true

module TlaRb
  module Tlc
    class DumpError < StandardError; end
    class BoundaryError < DumpError; end

    # Strict parser for TLC's text -dump format. Every record must contain all
    # projected variables; unknown syntax is an error rather than a dropped row.
    class DumpReader
      State = Struct.new(:values, :invariants, keyword_init: true)
      Edge = Struct.new(:src, :label_id, :action_name, :args, :dst, :step_rule_values, keyword_init: true)
      Result = Struct.new(:states, :edges, :raw_count, :initial_state, keyword_init: true)

      def parse(path:, model:, map: nil)
        text = File.binread(path).force_encoding(Encoding::UTF_8)
        raise DumpError, 'TLC dump is not valid UTF-8' unless text.valid_encoding?
        parse_text(text, model: model, map: map)
      rescue Errno::ENOENT => e
        raise DumpError, "TLC dump missing: #{e.message}"
      end

      def parse_text(text, model:, map: nil)
        fields = model.fields
        var_names = fields.map { |f| "v#{f.id}" } + %w[src tag bad inv rules]
        records = []
        current = nil
        text.each_line do |line|
          if (m = line.match(/^State (\d+):\s*$/))
            raise DumpError, 'record started before previous record was complete' if current
            current = { number: Integer(m[1]), vars: {} }
          elsif current && (m = line.match(/^\/\\\s+([A-Za-z][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/))
            key = m[1]
            raise DumpError, "unknown dump variable #{key}" unless var_names.include?(key)
            raise DumpError, "duplicate dump variable #{key}" if current[:vars].key?(key)
            current[:vars][key] = parse_value(m[2])
          elsif current && line.strip.empty?
            records << finish_record(current, var_names)
            current = nil
          elsif current
            raise DumpError, "unrecognized dump line in record #{current[:number]}: #{line.strip}"
          elsif !line.strip.empty?
            raise DumpError, "content outside dump record: #{line.strip}"
          end
        end
        records << finish_record(current, var_names) if current
        raise DumpError, 'empty TLC dump' if records.empty?
        convert(records, model: model, map: map)
      end

      private

      def finish_record(record, names)
        missing = names - record[:vars].keys
        raise DumpError, "record #{record[:number]} missing #{missing.join(', ')}" unless missing.empty?
        record
      end

      def parse_value(raw)
        case raw
        when 'TRUE' then true
        when 'FALSE' then false
        when /\A-?\d+\z/ then Integer(raw, 10)
        when /\A<<.*>>\z/m
          parse_tuple(raw[2...-2])
        else
          raise DumpError, "unsupported TLC value #{raw.inspect}"
        end
      end

      def parse_tuple(body)
        return [] if body.strip.empty?
        parts = []
        start = 0
        depth = 0
        body.chars.each_with_index do |c, i|
          depth += 1 if c == '<'
          depth -= 1 if c == '>'
          if c == ',' && depth.zero?
            parts << body[start...i].strip
            start = i + 1
          end
        end
        parts << body[start..].strip
        parts.map { |p| parse_value(p) }
      end

      def convert(records, model:, map:)
        initial = records.select { |r| r[:vars]['tag'] == 0 }
        raise DumpError, "expected exactly one initial record, found #{initial.length}" unless initial.length == 1
        initial_values = model.fields.to_h do |field|
          [field.name, initial.first[:vars].fetch("v#{field.id}")]
        end.freeze
        state_by_values = {}
        edges = []
        records.each do |r|
          v = r[:vars]
          raise BoundaryError, 'TLC found an out-of-domain state or intermediate arithmetic value' if v['bad'] == true
          values = model.fields.to_h { |f| [f.name, v.fetch("v#{f.id}")] }
          invs = v.fetch('inv')
          raise DumpError, 'invariant vector has wrong length' unless invs.is_a?(Array) && invs.length == model.invariants.length
          key = model.fields.map { |f| values.fetch(f.name) }
          if (existing = state_by_values[key])
            raise DumpError, "invariant vector differs for repeated state #{key.inspect}" unless existing.invariants == invs
          else
            state_by_values[key] = State.new(values: values.freeze, invariants: invs.freeze)
          end
          next if v['tag'].zero?

          label = model.labels.find { |l| l.id == v['tag'] }
          raise DumpError, "unknown transition label #{v['tag']}" unless label
          src_tuple = v.fetch('src')
          raise DumpError, 'source tuple has wrong length' unless src_tuple.is_a?(Array) && src_tuple.length == model.fields.length
          src = model.fields.zip(src_tuple).to_h { |f, value| [f.name, value] }
          edges << Edge.new(src: src.freeze, label_id: label.id, action_name: label.action_name,
                            args: label.args.freeze, dst: values.freeze, step_rule_values: v.fetch('rules').freeze)
        end
        Result.new(states: state_by_values.values.freeze, edges: edges.freeze, raw_count: records.length,
                   initial_state: initial_values)
      end
    end
  end
end
