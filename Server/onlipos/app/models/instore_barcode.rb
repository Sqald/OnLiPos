# 価格を埋め込んだインストアコード（値付けラベル）を読む。
#
# 肉・魚・総菜などをパックごとに計量して値付けするとき、計量器がラベルに印字する JAN 13桁のコード:
#   フラグ（02 / 20〜29 など、お店で使う番号）+ 品番 + 価格 + チェックデジット
# 品番の桁数はアカウントの設定（instore_barcode_item_digits）で決め、残りの桁が価格になる。
# 何グラムかは計量器の側だけが持ち、POS は「どの商品が何点、いくら」で集計する。
#
# 端末（lib/sale/instore_barcode.dart）と同じ読み方をすること。
class InstoreBarcode
  Result = Struct.new(:prefix, :item_code, :price, keyword_init: true)

  DEFAULT_PREFIXES = "02,20-29".freeze

  def initialize(account)
    @account = account
  end

  def enabled? = @account.instore_barcode_enabled

  # 読めたら Result、インストアコードでなければ nil
  def parse(code)
    return nil unless enabled?

    code = code.to_s
    return nil unless code.match?(/\A\d{13}\z/) && self.class.check_digit_valid?(code)

    prefix = self.class.prefixes(@account.instore_barcode_prefixes).find { |p| code.start_with?(p) }
    return nil unless prefix

    item_digits = @account.instore_barcode_item_digits
    price_digits = 12 - prefix.length - item_digits
    return nil if price_digits < 3

    item = code[prefix.length, item_digits]
    price = code[prefix.length + item_digits, price_digits].to_i
    Result.new(prefix: prefix, item_code: item, price: price)
  end

  # 品番に当たる商品。商品コードに品番（先頭の0を含む・含まない）か、フラグ＋品番を登録しておく
  def find_product(result, products)
    candidates = [ result.item_code, result.item_code.sub(/\A0+(?=\d)/, ""), result.prefix + result.item_code ].uniq
    products.where(code: candidates).min_by { |p| candidates.index(p.code) }
  end

  # ラベルの価格を、商品の税区分（税込 / 税抜）の単価にする
  def unit_price(result, product, tax_rate)
    included = @account.instore_price_tax_included
    return result.price if product.tax_tax_free? || included == product.tax_inclusive?

    rounding = @account.tax_rounding_method
    if included # 税込の価格 → 税抜の商品
      self.class.round(Rational(result.price * 100, 100 + tax_rate), rounding)
    else        # 税抜の価格 → 税込の商品
      self.class.round(Rational(result.price * (100 + tax_rate), 100), rounding)
    end
  end

  # "02,20-29" → ["02", "20", ..., "29"]
  def self.prefixes(text)
    text.to_s.split(/[,\s、]+/).flat_map do |part|
      if (m = part.match(/\A(\d+)-(\d+)\z/)) && m[1].length == m[2].length
        (m[1].to_i..m[2].to_i).map { |n| n.to_s.rjust(m[1].length, "0") }
      elsif part.match?(/\A\d+\z/)
        [ part ]
      else
        []
      end
    end.uniq.sort_by { |p| -p.length }
  end

  def self.valid_prefixes?(text)
    list = prefixes(text)
    list.any? && list.all? { |p| p.length.between?(1, 4) } && text.to_s.split(/[,\s、]+/).all? { |p| p.match?(/\A\d+(-\d+)?\z/) }
  end

  def self.check_digit_valid?(code)
    digits = code.chars.map(&:to_i)
    sum = digits[0, 12].each_with_index.sum { |d, i| i.odd? ? d * 3 : d }
    (10 - sum % 10) % 10 == digits[12]
  end

  def self.round(value, method)
    case method.to_s
    when "round_up" then value.ceil
    when "round_half_up" then value.round(half: :up)
    else value.floor
    end
  end
end
