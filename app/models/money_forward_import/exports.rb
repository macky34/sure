require "csv"

# Merges MoneyForward ME ledger exports into one UTF-8 CSV with fixed headers.
class MoneyForwardImport::Exports
  Error = Class.new(StandardError)

  INCLUDED = "計算対象".freeze
  DATE = "日付".freeze
  NAME = "内容".freeze
  # MoneyForward writes full-width parentheses; headers are compared after NFKC
  # normalization, which makes them ASCII.
  AMOUNT = "金額(円)".freeze
  ACCOUNT = "保有金融機関".freeze
  CATEGORY = "大項目".freeze
  SUBCATEGORY = "中項目".freeze
  NOTES = "メモ".freeze
  TRANSFER = "振替".freeze
  ID = "ID".freeze

  HEADERS = [ INCLUDED, DATE, NAME, AMOUNT, ACCOUNT, CATEGORY, SUBCATEGORY, NOTES, TRANSFER, ID ].freeze
  # Without the two flags, transfers would silently count as spending.
  REQUIRED_HEADERS = [ INCLUDED, DATE, NAME, AMOUNT, ACCOUNT, TRANSFER ].freeze

  # files: the exports' raw contents, in the order they were chosen.
  def initialize(files)
    @files = files
  end

  def to_csv
    rows = merged_rows
    raise Error, error_message(:no_rows) if rows.empty?

    CSV.generate do |csv|
      csv << HEADERS
      rows.each { |row| csv << row.values_at(*HEADERS) }
    end
  end

  private
    attr_reader :files

    # Exports can overlap. A row that is in several files is taken once, as the
    # last file has it.
    def merged_rows
      files.each.with_index(1).with_object({}) do |(content, number), merged|
        rows_in(content, number).each do |row|
          merged[[ row[ID], row[ACCOUNT], row[AMOUNT].to_s.start_with?("-") ]] = row
        end
      end.values
    end

    def rows_in(content, number)
      table = Import.parse_csv_str(decode(content))
      headers = table.headers.index_by { |header| header.to_s.unicode_normalize(:nfkc).strip }
      missing = REQUIRED_HEADERS - headers.keys
      raise Error, error_message(:missing_columns, number: number, columns: missing.join("、")) if missing.any?

      occurrences = Hash.new(0)
      table.map do |csv_row|
        row = HEADERS.index_with { |header| csv_row[headers[header]] if headers.key?(header) }
        row[ID] = row[ID].presence || fallback_id(row, occurrences)
        row
      end
    rescue CSV::MalformedCSVError => error
      raise Error, error_message(:malformed_csv, number: number, error: error.message)
    end

    # The same row gets the same ID in every export, and identical purchases
    # within one file get different ones.
    def fallback_id(row, occurrences)
      identity = row.values_at(DATE, NAME, AMOUNT, ACCOUNT)
      "row-#{Digest::SHA256.hexdigest([ *identity, occurrences[identity] += 1 ].to_json).first(32)}"
    end

    def decode(content)
      utf8 = content.dup.force_encoding(Encoding::UTF_8)
      return utf8.delete_prefix("\uFEFF") if utf8.valid_encoding?

      content.dup.force_encoding(Encoding::Windows_31J).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    end

    def error_message(key, **options)
      I18n.t("activerecord.errors.models.money_forward_import.#{key}", **options)
    end
end
