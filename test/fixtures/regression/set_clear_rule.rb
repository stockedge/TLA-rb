class SetClearRule
  def initialize; @on = false; end
  def set; @on = true; end
  def clear; @on = false; end
  def valid?; true; end
  def clear_requires_on?(old_on); !old_on || @on; end
end
