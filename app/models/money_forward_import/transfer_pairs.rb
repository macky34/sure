# Pairs the two sides of MoneyForward transfers, which its export lists as
# separate rows with nothing linking them: equal and opposite amounts in
# different accounts, closest dates first. A side that could belong to
# transfers between different accounts is left unpaired.
class MoneyForwardImport::TransferPairs
  include Enumerable

  MAX_DAYS = 4

  # amount follows Sure's sign: outflows are positive.
  Leg = Data.define(:record, :account, :date, :amount)

  def initialize(legs)
    @legs = legs
  end

  # Yields [outflow record, inflow record].
  def each(&block)
    pairs.each(&block)
  end

  private
    def pairs
      @pairs ||= @legs.reject { |leg| leg.amount.zero? }.group_by { |leg| leg.amount.abs }.values.flat_map { |legs| pair(legs) }
    end

    def pair(legs)
      outflows, inflows = legs.partition { |leg| leg.amount.positive? }

      (0..MAX_DAYS).flat_map do |days|
        ambiguous = ambiguous_legs(outflows, inflows, days) + ambiguous_legs(inflows, outflows, days)
        outflows -= ambiguous
        inflows -= ambiguous

        outflows.dup.filter_map do |outflow|
          inflow = candidates(outflow, inflows, days).first
          next if inflow.nil?

          outflows.delete(outflow)
          inflows.delete(inflow)
          [ outflow.record, inflow.record ]
        end
      end
    end

    def ambiguous_legs(legs, others, days)
      legs.select { |leg| candidates(leg, others, days).map(&:account).uniq.many? }
    end

    def candidates(leg, others, days)
      others.select { |other| other.account != leg.account && (other.date - leg.date).abs == days }
    end
end
