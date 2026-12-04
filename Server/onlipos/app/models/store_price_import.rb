require "csv"

# 店舗価格を CSV で設定する。一部の商品だけを書いたファイルでよい。
#
#   商品コード,価格,期限
#   4901234567890,198,2026-12-31   ← この店舗の価格を 198 円にし、12/31 まで使う
#   4909876543210,,                ← 価格が空欄なら、この店舗の価格を消して基本価格に戻す
#
# 見出しは「商品コード / code」「価格 / 店舗価格 / price」「期限 / ends_on」。期限は空欄なら無期限。
# 1行でも誤りがあれば何も変えず、誤りのある行を返す。
class StorePriceImport
  MAX_ROWS = 50_000
  HEADERS = { code: %w[商品コード code], price: %w[価格 店舗価格 price], ends_on: %w[期限 ends_on] }.freeze

  Result = Struct.new(:updated, :removed, :errors, keyword_init: true) do
    def ok? = errors.empty?
  end

  def initialize(store)
    @store = store
  end

  def run(text)
    rows = CSV.parse(text, headers: true)
    columns = HEADERS.transform_values { |names| rows.headers.compact.find { |h| names.include?(h.strip) } }
    return failure("1行目に「商品コード」と「価格」の見出しが必要です") unless columns[:code] && columns[:price]
    return failure("#{MAX_ROWS}行までにしてください") if rows.size > MAX_ROWS

    products = load_products(rows.map { |r| r[columns[:code]].to_s.strip })
    errors = []
    changes = rows.each_with_index.filter_map do |row, i|
      parse_row(row, i + 2, columns, products, errors)
    end
    return Result.new(updated: 0, removed: 0, errors: errors.first(50)) if errors.any?

    apply(changes)
  rescue CSV::MalformedCSVError => e
    failure("CSVの形式が正しくありません（#{e.message}）")
  end

  private

  def failure(message) = Result.new(updated: 0, removed: 0, errors: [ message ])

  def load_products(codes)
    codes.uniq.each_slice(1000).each_with_object({}) do |slice, map|
      @store.user.products.where(code: slice).each { |p| map[p.code] = p }
    end
  end

  def parse_row(row, line, columns, products, errors)
    code = row[columns[:code]].to_s.strip
    return nil if code.empty? && row.fields.all?(&:blank?)

    product = products[code]
    return errors.push("#{line}行目: 商品コード「#{code}」の商品がありません") && nil unless product

    price_text = row[columns[:price]].to_s.strip.delete(",")
    amount = nil
    unless price_text.empty?
      return errors.push("#{line}行目: 価格は0以上の整数で入れてください") && nil unless price_text.match?(/\A\d{1,9}\z/)

      amount = price_text.to_i
    end

    ends_on = nil
    ends_text = columns[:ends_on] && row[columns[:ends_on]].to_s.strip
    if ends_text.present?
      ends_on = parse_date(ends_text)
      return errors.push("#{line}行目: 期限は 2026-12-31 の形で入れてください") && nil unless ends_on
      return errors.push("#{line}行目: 期限が過ぎています") && nil if ends_on < Date.current
    end
    { product: product, amount: amount, ends_on: ends_on }
  end

  def parse_date(text)
    Date.strptime(text.tr("/", "-"), "%Y-%m-%d")
  rescue Date::Error
    nil
  end

  def apply(changes)
    updated = removed = 0
    existing = Price.where(store: @store, product_id: changes.map { |c| c[:product].id }).index_by(&:product_id)
    Price.transaction do
      changes.each do |change|
        price = existing[change[:product].id]
        if change[:amount].nil?
          next unless price

          price.destroy!
          removed += 1
        else
          price ||= Price.new(store: @store, product: change[:product])
          price.update!(amount: change[:amount], ends_on: change[:ends_on])
          updated += 1
        end
      end
    end
    Result.new(updated: updated, removed: removed, errors: [])
  end
end
