class InitialViolation
  def initialize; @x = 0; end
  def stay; end
  def safe?; @x > 0; end
end
