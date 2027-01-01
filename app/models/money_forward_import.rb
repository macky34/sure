# Imports the household ledger CSVs that MoneyForward ME exports, one file per
# year from the app or per month from the web. Any number of files are merged
# into one import, so that both sides of a transfer across a year end are seen
# together.
#
# The rows show what the person can edit. The transfer and calculation flags
# and the MoneyForward ID stay in the merged CSV, found by source_row_number.
class MoneyForwardImport < Import
  CURRENCY = "JPY".freeze
  MAX_ROW_COUNT = 50_000
  ROW_BATCH_SIZE = 5_000
  # Imported transactions keep their MoneyForward ID in extra under this key, so
  # a later import can skip them. It stays out of external_id, as Monarch's does:
  # provider sync only claims entries without one.
  EXTRA_KEY = "money_forward".freeze
  UNCATEGORIZED = "未分類".freeze

  # The export has institution names but no account types.
  CREDIT_CARD_NAME = /カード|card|アメックス|american express|ダイナース|jcb|visa/i
  NOT_CREDIT_CARD_NAME = /デビット|debit|プリペイド|prepaid|ポイント|point|電子マネー|ローン|銀行/i
  INVESTMENT_NAME = /証券|securities/i

  after_create :set_mappings

  DEFAULT_COLUMN_MAPPINGS = {
    signage_convention: "inflows_positive",
    number_format: "1,234",
    date_format: "%Y/%m/%d",
    date_col_label: Exports::DATE,
    name_col_label: Exports::NAME,
    amount_col_label: Exports::AMOUNT,
    account_col_label: Exports::ACCOUNT,
    category_col_label: Exports::SUBCATEGORY,
    notes_col_label: Exports::NOTES
  }.freeze

  def self.default_column_mappings
    DEFAULT_COLUMN_MAPPINGS
  end

  # Several files are merged by the web flow.
  def self.api_creatable?
    false
  end

  # Replaces the files and builds the rows and suggested mappings. Raises
  # MoneyForwardImport::Exports::Error when a file isn't a MoneyForward export.
  def attach_exports!(files, user: Current.user)
    merged = MoneyForwardImport::Exports.new(files).to_csv

    transaction do
      forget_parsed_csv
      update!(raw_file_str: merged, col_sep: ",")
      generate_rows_from_csv
      reload
      sync_mappings(user: user)
    end
  end

  def generate_rows_from_csv
    rows.destroy_all
    category_keys = CategoryKeys.new(family, csv_rows.map { |row| category_names(row) })

    mapped_rows = csv_rows.map.with_index(1) do |row, index|
      {
        source_row_number: index,
        account: row[Exports::ACCOUNT].to_s,
        date: normalized_date(row[Exports::DATE]),
        amount: sanitize_number(row[Exports::AMOUNT]).to_s,
        currency: CURRENCY,
        name: row[Exports::NAME].presence || row[Exports::NOTES].presence || default_row_name,
        category: transfer_row?(row) ? "" : category_keys.key_for(*category_names(row)),
        notes: row[Exports::NOTES].to_s
      }
    end

    mapped_rows.each_slice(ROW_BATCH_SIZE) { |batch| rows.insert_all!(batch) }
    update_column(:rows_count, rows.count)
  end

  def import!
    transaction do
      mappings.each(&:create_mappable!)

      transactions = new_rows.map { |row| build_transaction(row) }
      next if transactions.empty?

      Transaction.import!(transactions, recursive: true)
      link_transfers!(transactions.select(&:transfer?))
    end
  end

  def dry_run
    importable = new_rows
    super.merge(transactions: importable.size, transfers: transfer_row_pairs(importable).count)
  end

  def new_account_attributes(name)
    { currency: CURRENCY, accountable: new_accountable_class(name).new }
  end

  def new_account_option_label(name)
    I18n.t("imports.money_forward.new_account", type: new_accountable_class(name).singular_display_name)
  end

  def mapping_steps
    [ Import::CategoryMapping, Import::AccountMapping ]
  end

  def required_column_keys
    %i[date amount]
  end

  def column_keys
    %i[date amount name category account notes]
  end

  def csv_template
    nil
  end

  def max_row_count
    MAX_ROW_COUNT
  end

  private
    def set_mappings
      assign_attributes(self.class.default_column_mappings)
      save!
    end

    def new_accountable_class(name)
      if name.match?(INVESTMENT_NAME)
        Investment
      elsif name.match?(CREDIT_CARD_NAME) && !name.match?(NOT_CREDIT_CARD_NAME)
        CreditCard
      else
        Depository
      end
    end

    def normalized_date(value)
      year, month, day = value.to_s.match(%r{\A(\d{4})[/\-.](\d{1,2})[/\-.](\d{1,2})\z})&.captures
      return value.to_s unless year

      format("%s/%02d/%02d", year, month.to_i, day.to_i)
    end

    def category_names(csv_row)
      names = [ csv_row[Exports::CATEGORY].to_s, csv_row[Exports::SUBCATEGORY].to_s ]
      names.first == UNCATEGORIZED ? [ "", "" ] : names.map { |name| name == UNCATEGORIZED ? "" : name }
    end

    def transfer_row?(csv_row)
      csv_row[Exports::TRANSFER] == "1"
    end

    def csv_row_for(row)
      csv_rows[row.source_row_number - 1]
    end

    # MoneyForward leaves transfers out of its totals too, but a transfer's kind
    # already does that here, and an excluded entry can't be matched to its
    # other side.
    def excluded_row?(csv_row)
      csv_row[Exports::INCLUDED] == "0" && !transfer_row?(csv_row)
    end

    def build_transaction(row)
      csv_row = csv_row_for(row)

      Transaction.new(
        category: mapped_category(row.category),
        kind: transfer_row?(csv_row) ? "funds_movement" : "standard",
        extra: { EXTRA_KEY => { "id" => csv_row[Exports::ID] } },
        entry: Entry.new(
          account: mapped_account!(row),
          date: row.date_iso,
          amount: row.signed_amount,
          name: row.name,
          currency: row.currency,
          notes: row.notes.presence,
          excluded: excluded_row?(csv_row),
          import: self,
          import_locked: true
        )
      )
    end

    def mapped_category(key)
      @mapped_categories ||= {}
      @mapped_categories.fetch(key) { @mapped_categories[key] = mappings.categories.mappable_for(key) }
    end

    def mapped_account!(row)
      @mapped_accounts ||= {}
      @mapped_accounts[row.account] ||= mappings.accounts.mappable_for(row.account) ||
        raise(Import::MappingError, I18n.t("imports.money_forward.unmapped_account", account: row.account.presence || "-"))
    end

    # Without the rows an earlier import already brought into the same account.
    def new_rows
      imported = imported_keys
      account_ids = mappings.accounts.pluck(:key, :mappable_id).to_h

      rows_ordered.reject do |row|
        imported.include?([ account_ids[row.account], csv_row_for(row)[Exports::ID], row.amount.to_d.positive? ])
      end
    end

    # [account ID, MoneyForward ID, inflow?] of what earlier imports brought into
    # the accounts this one goes to. The direction keeps the two sides of a
    # transfer apart in case they share an ID.
    def imported_keys
      Transaction.joins(:entry)
        .where(entries: { account_id: mappings.accounts.where.not(mappable_id: nil).select(:mappable_id) })
        .where("transactions.extra -> ? IS NOT NULL", EXTRA_KEY)
        .pluck("entries.account_id", "transactions.extra", "entries.amount")
        .to_set { |account_id, extra, amount| [ account_id, extra.dig(EXTRA_KEY, "id"), amount.negative? ] }
    end

    def transfer_row_pairs(candidates)
      legs = candidates.select { |row| row.valid? && transfer_row?(csv_row_for(row)) }.map do |row|
        TransferPairs::Leg.new(record: row, account: row.account, date: Date.iso8601(row.date_iso), amount: row.signed_amount)
      end
      TransferPairs.new(legs)
    end

    # A transfer without a clear other side keeps its funds_movement kind, which
    # leaves it out of income and expenses.
    def link_transfers!(transactions)
      legs = transactions.map do |transaction|
        entry = transaction.entry
        TransferPairs::Leg.new(record: transaction, account: entry.account, date: entry.date, amount: entry.amount)
      end

      TransferPairs.new(legs).each do |outflow, inflow|
        Transfer.create!(outflow_transaction: outflow, inflow_transaction: inflow, status: "confirmed")
        apply_transfer_kind!(outflow, to: inflow.entry.account)
      end
    end

    # Sure budgets a transfer into an investment account as a contribution.
    # MoneyForward never counts a transfer as spending, so that choice is made
    # here as Transfer#update_investment_contribution! would.
    def apply_transfer_kind!(outflow, to:)
      kind = Transfer.kind_for_account(to, from_account: outflow.entry.account)

      if kind == "investment_contribution"
        outflow.lock_attr!(:kind)
      else
        outflow.update!(kind: kind)
      end
    end
end
