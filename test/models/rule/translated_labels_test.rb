require "test_helper"

class Rule::TranslatedLabelsTest < ActiveSupport::TestCase
  setup do
    @registry = Rule.new(family: families(:dylan_family), resource_type: "transaction").registry
  end

  test "labels are translated where the language has them" do
    I18n.with_locale(:ja) do
      assert_equal "入出金の名称", label_of(@registry.condition_filters, "transaction_name")
      assert_equal "予算とレポートから除外", label_of(@registry.action_executors, "exclude_transaction")
      assert_equal "入出金のカテゴリを設定", label_of(@registry.action_executors, "set_transaction_category")
    end
  end

  test "labels stay in English where the language has no translation" do
    I18n.with_locale(:fr) do
      assert_equal "Transaction name", label_of(@registry.condition_filters, "transaction_name")
      assert_equal "Exclude from budgeting and reports", label_of(@registry.action_executors, "exclude_transaction")
      assert_equal "Set transaction category", label_of(@registry.action_executors, "set_transaction_category")
    end
  end

  test "Japanese payment schedules name the day of the month" do
    I18n.with_locale(:ja) { assert_equal "15日", 15.ordinalize }
  end

  private
    def label_of(items, key)
      items.find { |item| item.key == key }.label
    end
end
