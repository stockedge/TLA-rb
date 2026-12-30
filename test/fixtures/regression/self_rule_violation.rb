class SelfRuleViolation
  def initialize; @x = 0; end
  def stay; end
  def valid?; true; end
  def no_stay?(old_x); @x != old_x; end
end
