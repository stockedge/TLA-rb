class IntermediateOverflow
  def initialize; @x = 1_000_000; end
  def overflow; @x = @x + 1; end
  def safe?; true; end
end
