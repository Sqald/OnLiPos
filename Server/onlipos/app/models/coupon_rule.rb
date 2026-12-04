# クーポンの自動発行のきまり。会計が trigger_min_total 円以上なら、次回使える1回きりのクーポン
# （valid_days 日のあいだ有効）を作り、レシートに印字する。オフライン会計では発行しない。
class CouponRule < ApplicationRecord
  include Auditable

  belongs_to :user
  has_many :coupons, dependent: :nullify
  enum :discount_type, { amount: 0, percent: 1 }, prefix: :discount

  validates :name, presence: true, length: { maximum: 40 }
  validates :trigger_min_total, :min_total, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :discount_value, numericality: { only_integer: true, greater_than: 0 }
  validates :discount_value, numericality: { less_than_or_equal_to: 100 }, if: :discount_percent?
  validates :valid_days, numericality: { only_integer: true, in: 1..365 }

  CODE_CHARS = (("A".."Z").to_a + ("2".."9").to_a - %w[I O]).freeze

  # 会計に当てはまるきまり（条件の金額がいちばん高いもの）でクーポンを発行する。当てはまらなければ nil
  def self.issue_for(sale)
    date = sale.sold_at.in_time_zone.to_date
    rule = sale.user.coupon_rules.where(active: true)
               .where(trigger_min_total: ..sale.total_amount)
               .where("starts_on IS NULL OR starts_on <= ?", date)
               .where("ends_on IS NULL OR ends_on >= ?", date)
               .order(trigger_min_total: :desc, id: :asc).first
    rule&.issue!(sale, date)
  end

  def issue!(sale, date)
    coupon = user.coupons.create!(
      code: unique_code, name: name, discount_type: discount_type, discount_value: discount_value, min_total: min_total,
      starts_on: date, ends_on: date + (valid_days - 1), usage_limit: 1, coupon_rule: self, issued_sale: sale
    )
    self.class.where(id: id).update_all("issued_count = issued_count + 1")
    coupon
  end

  # レシートに載せるクーポンの内容（文字列だけ）
  def self.receipt_entry(coupon)
    return nil unless coupon

    benefit = coupon.discount_percent? ? "#{coupon.discount_value}%引き" : "#{ReceiptLayout.yen(coupon.discount_value)}引き"
    {
      "code" => coupon.code, "name" => coupon.name, "benefit" => benefit,
      "condition" => coupon.min_total.positive? ? "#{ReceiptLayout.yen(coupon.min_total)}以上のお会計で使えます" : "",
      "ends_on" => coupon.ends_on.iso8601
    }
  end

  private

  def unique_code
    loop do
      code = "AC-" + Array.new(8) { CODE_CHARS.sample(random: SecureRandom) }.join
      return code unless user.coupons.exists?(code: code)
    end
  end
end
