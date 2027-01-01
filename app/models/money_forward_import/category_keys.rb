# Names MoneyForward's large and middle categories as the "Parent: Child" keys
# Import::CategoryMapping reads. Sure's category names are unique in a family,
# so a middle category whose name is already taken under another parent gets its
# parent's name added: サブスク（通信費）.
class MoneyForwardImport::CategoryKeys
  # pairs: every [large, middle] name pair in the import.
  def initialize(family, pairs)
    @family = family
    pairs = pairs.uniq
    @large_names = pairs.map(&:first).to_set
    @parents_by_middle = pairs.group_by(&:last).transform_values { |group| group.map(&:first).uniq }
    @keys = {}
  end

  def key_for(large, middle)
    @keys[[ large, middle ]] ||= build(large, middle)
  end

  private
    def build(large, middle)
      return label(large) if middle.blank? || middle == large
      return label(middle) if large.blank?

      "#{label(large)}: #{child_name(large, middle)}"
    end

    def child_name(large, middle)
      name = label(middle)
      qualified = "#{name}（#{label(large)}）"
      return qualified if existing[qualified]
      return name if existing[name]&.parent&.name == label(large)

      taken?(large, middle) ? qualified : name
    end

    def taken?(large, middle)
      return true if @parents_by_middle[middle].many? || @large_names.include?(middle)

      category = existing[label(middle)]
      category.present? && (category.parent_id.present? || category.subcategories.any?)
    end

    def existing
      @existing ||= @family.categories.includes(:parent, :subcategories).index_by(&:name)
    end

    # A colon separates parent from child in the key.
    def label(name)
      name.tr(":", "：")
    end
end
