class DomainEscape
  def initialize; @x = 0; end
  def escape; @x = 1; end
  def safe?; true; end
end
