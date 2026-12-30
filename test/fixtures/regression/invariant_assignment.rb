class InvariantAssignment
  def initialize; @x = 0; end
  def stay; end
  def invalid?; @x = 0; true; end
end
