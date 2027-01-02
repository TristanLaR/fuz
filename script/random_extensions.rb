# frozen_string_literal: true

# Executable stand-ins for the specific APIs below. Keep them in each
# reproducer so a failure can be run with plain Ruby and no project code.
module RandomExtensions
  RULES = {
    rails: %w[Rails/FindBy Rails/Present],
    rspec: %w[RSpec/Eq RSpec/SingleArgumentMessageChain]
  }.freeze

  def self.rails(random)
    field = %w[id rank score].sample(random: random)
    limit = random.rand(2..12)
    lookup = ["k % #{limit}", "(k + #{limit}) % 7", "k.even? ? 1 : 0"].sample(random: random)
    <<~RUBY
      class Book
        def self.where(**query)
          p query
          new((0...#{limit}).select { |n| query.fetch(:#{field}) == n })
        end
        def initialize(rows) = @rows = rows
        def take = @rows.first
        def self.find_by(**query)
          relation = where(**query)
          relation.take
        end
      end
      class Array
        def blank? = empty?
        def present? = !empty?
      end
      30.times do |k|
        result = Book.where(#{field}: #{lookup}).take
        rows = [result].compact
        p result
        p rows unless rows.blank?
      end
    RUBY
  end

  def self.rspec(random)
    offset = random.rand(1..20)
    argument = ["k + #{offset}", "(k % #{offset})", "[k, #{offset}].first", "(k.even? ? k : #{offset})"].sample(random: random)
    message = %w[name title count ready?].sample(random: random)
    key = [":#{message}", "'#{message}'"].sample(random: random)
    <<~RUBY
      def it = yield
      def expect(value)
        @actual = value
        self
      end
      def self.to(result) = p(result)
      def be = @actual
      def eq(value) = (@actual == value)
      def receive(key) = [:receive, key.to_sym]
      def receive_message_chain(key) = [:receive, key.to_sym]
      30.times do |k|
        it { expect(k).to be ==#{argument} }
        it { expect(k).to receive_message_chain(#{key}) }
      end
    RUBY
  end
end
