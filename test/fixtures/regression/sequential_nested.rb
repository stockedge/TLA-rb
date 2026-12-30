class SequentialNested
  def initialize; @left = 0; @right = 0; end
  def move(n)
    if @left == 0
      @left = @left + n
      @right = @left
      if @right == 1
        @left = @left + 1
      end
    else
      @right = @left
    end
  end
  def valid?; (@left >= 0) && (@right >= 0); end
end
