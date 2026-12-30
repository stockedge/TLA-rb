class Stock
  def initialize
    @left = 2
  end

  def take(n)
    if @left > 0
      @left = @left - n
    end
  end

  def nonnegative?
    @left >= 0
  end
end
