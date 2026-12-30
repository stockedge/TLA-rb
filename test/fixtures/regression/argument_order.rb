class ArgumentOrder
  def initialize; @x = 0; end
  def combine(a, b); @x = a + b; end
  def valid?; @x >= 0; end
end
