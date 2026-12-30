class StepRuleIncrease
  def initialize; @left = 0; end
  def take(n); if @left < 2; @left = @left + n; end; end
  def nonnegative?; @left >= 0; end
  def never_grows?(old_left, n); @left <= old_left; end
end
