class UnselectedOverflow
  def initialize; @x = 0; end
  def skip; if false; @x = 1_000_000 + 1; end; end
  def safe?; true; end
end
