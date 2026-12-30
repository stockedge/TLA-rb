class SendCall
  def initialize; @x = 0; end
  def stay; send(:puts, 1); end
  def valid?; true; end
end
