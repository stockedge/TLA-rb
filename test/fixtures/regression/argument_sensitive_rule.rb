class ArgumentSensitiveRule
  def initialize; @x = 0; end
  def stay(n); end
  def valid?; true; end
  def reject_two?(old_x, n); n != 2; end
end
