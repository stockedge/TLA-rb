class DelayedViolation
  def initialize; @x = 0; end
  def advance(n)
    if @x < 3
      @x = @x + 1
    end
  end
  def safe?; @x < 3; end
end
