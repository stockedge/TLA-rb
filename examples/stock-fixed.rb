class Stock
  def initialize
    @left = 2
  end

  def take(n)
    if @left >= n
      @left = @left - n
    end
  end

  def nonnegative?
    @left >= 0
  end
end
