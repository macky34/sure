require "test_helper"

class MoneyForwardImport::TransferPairsTest < ActiveSupport::TestCase
  test "pairs the closest dates and ignores sides too far apart" do
    assert_equal [ [ :out, :near ] ], pairs(leg(:out, "A", 1, 100), leg(:far, "B", 3, -100), leg(:near, "B", 2, -100))
    assert_empty pairs(leg(:out, "A", 1, 100), leg(:in, "B", 6, -100))
  end

  test "never pairs within one account or different amounts" do
    assert_empty pairs(leg(:out, "A", 1, 100), leg(:in, "A", 1, -100))
    assert_empty pairs(leg(:out, "A", 1, 100), leg(:in, "B", 1, -99))
  end

  test "pairs repeated transfers between the same accounts" do
    assert_equal 2, pairs(leg(:a, "A", 1, 100), leg(:b, "A", 1, 100), leg(:c, "B", 1, -100), leg(:d, "B", 1, -100)).size
  end

  test "leaves sides that could belong to different accounts unpaired" do
    assert_empty pairs(leg(:a, "A", 1, 100), leg(:b, "B", 1, -100), leg(:c, "C", 1, -100))
  end

  private
    def leg(record, account, day, amount)
      MoneyForwardImport::TransferPairs::Leg.new(record: record, account: account, date: Date.new(2026, 1, day), amount: amount)
    end

    def pairs(*legs)
      MoneyForwardImport::TransferPairs.new(legs).to_a
    end
end
