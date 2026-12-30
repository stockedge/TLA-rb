# frozen_string_literal: true

# Test-only wrapper that mutates emitted TLA+ while keeping Ruby source, Core
# IR, input labels and the dump adapter unchanged.
class TlaRbFaultEmitter
  def initialize(&mutation)
    @base = TlaRb::Tlc::Emitter.new
    @mutation = mutation
  end

  def emit(model:, out_dir:)
    artifact = @base.emit(model: model, out_dir: out_dir)
    text = File.binread(artifact.tla_path)
    changed = @mutation.call(text, model)
    File.binwrite(artifact.tla_path, changed)
    artifact
  end
end
