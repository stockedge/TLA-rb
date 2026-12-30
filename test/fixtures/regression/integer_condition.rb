class IntegerCondition
  def initialize; @x = 0; end
  def stay; if 1; @x = 0; end; end
  def valid?; true; end
end
