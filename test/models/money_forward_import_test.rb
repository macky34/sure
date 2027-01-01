require "test_helper"

class MoneyForwardImportTest < ActiveSupport::TestCase
  HEADER = "計算対象,日付,内容,金額（円）,保有金融機関,大項目,中項目,メモ,振替,ID\n".freeze

  setup do
    @family = families(:empty)
    @family.update!(currency: "JPY")
  end

  test "merges Shift_JIS and UTF-8 files and takes an overlapping row once" do
    import = import_files("money_forward_2025.csv", "money_forward_2026.csv")

    assert_equal 8, import.rows_count
    assert import.cleaned?
    assert_includes import.rows.pluck(:name), "架空スーパー"
    assert_includes import.rows.pluck(:name), "ﾃｽﾄ①商店"
  end

  test "imports amounts, categories, notes and excluded rows" do
    publish import_files("money_forward_2025.csv", "money_forward_2026.csv")

    groceries = entry("架空スーパー")
    assert_equal [ 3240, "JPY", Date.new(2025, 12, 28), false ], [ groceries.amount.to_i, groceries.currency, groceries.date, groceries.excluded ]
    assert_equal [ "食料品", "食費" ], [ groceries.transaction.category.name, groceries.transaction.category.parent.name ]

    assert_equal(-250000, entry("給与").amount.to_i)
    assert_equal "12月分", entry("給与").notes
    assert entry("立替分").excluded
    assert_nil entry("ﾃｽﾄ①商店").transaction.category
  end

  test "keeps middle categories that share a name under their own parents" do
    publish import_files("money_forward_2025.csv", "money_forward_2026.csv")

    assert_equal [ "サブスク（通信費）", "通信費" ], category_and_parent("架空動画サービス")
    assert_equal [ "サブスク（教養・教育）", "教養・教育" ], category_and_parent("架空雑誌サービス")

    later = import_csv("1,2026/01/05,架空音楽サービス,-980,架空カード,通信費,サブスク,,0,mf-101\n")
    publish later
    assert_equal [ "サブスク（通信費）", "通信費" ], category_and_parent("架空音楽サービス")
  end

  test "links both sides of a transfer across files and counts neither as spending" do
    publish import_files("money_forward_2025.csv", "money_forward_2026.csv")

    transfer = Transfer.find_by!(outflow_transaction: entry("振込 テスト証券").transaction)
    assert transfer.confirmed?
    assert_equal entry("入金 テスト銀行").transaction, transfer.inflow_transaction
    assert_equal %w[funds_movement funds_movement], [ transfer.outflow_transaction.kind, transfer.inflow_transaction.kind ]
    assert transfer.outflow_transaction.locked?(:kind)
    assert_not transfer.outflow_transaction.entry.excluded
  end

  test "a transfer whose other side isn't in the files stays out of spending" do
    publish import_csv("0,2026/01/05,ATM 引き出し,-10000,テスト銀行,未分類,未分類,,1,mf-201\n")

    assert_equal "funds_movement", entry("ATM 引き出し").transaction.kind
    assert_equal 0, Transfer.where(outflow_transaction: entry("ATM 引き出し").transaction).count
  end

  test "creates accounts of the type their names suggest" do
    publish import_files("money_forward_2025.csv", "money_forward_2026.csv")

    assert_equal({ "テスト銀行" => "Depository", "架空カード" => "CreditCard", "テスト証券" => "Investment" },
      @family.accounts.pluck(:name, :accountable_type).to_h)
    assert_equal [ "JPY" ], @family.accounts.distinct.pluck(:currency)
  end

  test "a later import skips transactions an earlier one brought in" do
    publish import_files("money_forward_2025.csv")
    later = import_files("money_forward_2025.csv", "money_forward_2026.csv")

    assert_equal 3, later.dry_run[:transactions]
    assert_difference -> { @family.entries.count }, 3 do
      publish later
    end
  end

  test "rows without an ID stay separate within a file and match across files" do
    content = "計算対象,日付,内容,金額（円）,保有金融機関,振替\n" + "1,2026/01/05,架空バス,-230,テスト銀行,0\n" * 2
    import = @family.imports.create!(type: "MoneyForwardImport")
    import.attach_exports!([ content, content ])

    assert_equal 2, import.rows_count
  end

  test "reverting removes the transactions, transfers and accounts" do
    import = publish(import_files("money_forward_2025.csv", "money_forward_2026.csv"))

    assert_difference -> { Transfer.count }, -1 do
      import.revert
    end
    assert_equal [ 0, 0, "pending" ], [ @family.entries.count, @family.accounts.count, import.reload.status ]
  end

  test "refuses files that aren't MoneyForward exports" do
    import = @family.imports.create!(type: "MoneyForwardImport")

    error = assert_raises(MoneyForwardImport::Exports::Error) { import.attach_exports!([ "日付,内容\n2026/01/01,x\n" ]) }
    assert_match "振替", error.message
    assert_raises(MoneyForwardImport::Exports::Error) { import.attach_exports!([ HEADER ]) }
    assert_not import.reload.uploaded?
  end

  private
    def import_files(*names)
      import = @family.imports.create!(type: "MoneyForwardImport")
      import.attach_exports!(names.map { |name| file_fixture("imports/#{name}").binread })
      import
    end

    def import_csv(rows)
      import = @family.imports.create!(type: "MoneyForwardImport")
      import.attach_exports!([ HEADER + rows ])
      import
    end

    def publish(import)
      import.publish
      assert_equal "complete", import.reload.status, import.error
      import
    end

    def entry(name)
      @family.entries.find_by!(name: name)
    end

    def category_and_parent(name)
      category = entry(name).transaction.category
      [ category.name, category.parent.name ]
    end
end
