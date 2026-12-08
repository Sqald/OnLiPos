# 返品1回分の組み立て。返金する明細と、支払方法ごとの内訳を決める。
#
# 通常の返品は、選んだ明細だけを返金する。
# 打ち直し（reissue）は、残りの明細をすべて返金してから、返品しない商品の会計を新しく登録する。
# お客様との間で動くお金（net）はどちらも同じ指定で、打ち直しでは
#   返金の内訳 = 新しい会計の支払い + net
# になる。新しい会計の金額は元の支払額を引き継ぐ（今の価格・値引きで計算し直さない）。
class RefundPlan
  Kept = Struct.new(:saledetail, :quantity, :subtotal, keyword_init: true)

  attr_reader :refund, :net_payments, :net_total, :new_total, :remaining_paid

  # items: [[Saledetail, 返品する数量], ...]
  # requested: 端末が指定したお客様に返す内訳 [{ method: 数値, amount: }, ...]
  def initialize(sale, items, reissue: false, requested: nil)
    @sale = sale
    @calculator = RefundCalculator.new(sale)
    @tax = TaxCalculator.new(sale.user.tax_rounding_method)
    @remaining_paid = unrefunded_payments

    partial = @calculator.calculate(items)
    @kept = reissue ? kept_lines(partial) : []
    if reissue?
      @refund = @calculator.calculate(sale.saledetails.filter_map { |d|
        quantity = @calculator.remaining_quantity(d)
        [ d, quantity ] if quantity.positive?
      })
      @breakdowns = @tax.breakdowns(@kept.map { |k| { amount: k.subtotal, tax_rate: k.saledetail.tax_rate, tax_type: k.saledetail.tax_type } })
      @new_total = @breakdowns.sum(&:taxable_amount)
    else
      @refund = partial
      @new_total = 0
    end
    @net_total = @refund.total_amount - @new_total
    raise RefundCalculator::Error, "打ち直すと金額が増えるため、返品分だけの返金にしてください" if @net_total.negative?

    @requested = requested
    @net_payments = requested ? validated(requested) : proportional(@net_total)
    @new_payments = reissue? ? payments_for_new_sale : {}
  end

  def reissue? = @kept.any?

  def save_refund_payments!(record)
    amounts = @new_payments.merge(@net_payments) { |_method, new_amount, net| new_amount + net }
    amounts.each do |method, amount|
      next unless amount.positive?

      record.refund_payments.create!(method: method, amount: amount, external_reference: reference_for(method))
    end
  end

  # 返品しない商品の会計を登録し、[会計, レシート] を返す。呼び出し側のトランザクション内で使う
  def reissue!(pos_token:, employee:, session:)
    sale = Sale.create!(
      user: @sale.user, store: @sale.store, pos_token: pos_token, employee: employee, register_session: session,
      business_date: session&.business_date || Date.current, sold_at: Time.current,
      customer: @sale.customer, customer_gender: @sale.customer_gender, customer_age_group: @sale.customer_age_group,
      age_verified: @sale.age_verified, discount_approver: @sale.discount_approver,
      total_amount: @new_total, subtotal_ex_tax: @breakdowns.sum(&:amount_ex_tax), tax_amount: @breakdowns.sum(&:tax_amount),
      payment_method: main_method
    )
    lines = @kept.map { |kept| create_detail!(sale, kept, employee, pos_token) }
    sale.update_columns(total_discount: sale.saledetails.sum(:discount_amount))
    @breakdowns.each do |b|
      sale.sale_tax_breakdowns.create!(tax_rate: b.tax_rate, tax_type: b.tax_type, taxable_amount: b.taxable_amount,
                                       amount_ex_tax: b.amount_ex_tax, tax_amount: b.tax_amount)
    end

    paid = @new_payments.select { |_, amount| amount.positive? }
    paid = { main_method => 0 } if paid.empty?
    originals = @sale.sale_payments.index_by(&:method)
    payments = paid.map do |method, amount|
      original = originals[method]
      sale.sale_payments.create!(method: method, amount: amount, label: original&.label,
                                 external_reference: original&.external_reference, terminal_provider: original&.terminal_provider)
      { method: PaymentMethods::VALUES[method.to_sym], amount: amount, label: original&.label }
    end
    apply_loyalty!(sale, payments)

    receipt = ReceiptDocument.sale(sale, lines: lines, discounts: [], note: "返品後の打ち直し")
    JournalEntry.create_from_sale!(sale, sale.saledetails, payments, receipt: receipt)
    [ sale, receipt ]
  end

  private

  def unrefunded_payments
    paid = @sale.sale_payments.group(:method).sum(:amount)
    refunded = RefundPayment.joins(:refund).where(refunds: { sale_id: @sale.id }).group(:method).sum(:amount)
    paid.to_h { |method, amount| [ method, [ amount - refunded.fetch(method, 0), 0 ].max ] }
  end

  def kept_lines(partial)
    returning = partial.lines.index_by { |line| line.saledetail.id }
    @sale.saledetails.sort_by(&:id).filter_map do |detail|
      line = returning[detail.id]
      quantity = @calculator.remaining_quantity(detail) - (line&.quantity || 0)
      next unless quantity.positive?

      Kept.new(saledetail: detail, quantity: quantity,
               subtotal: @calculator.line_amount(detail, @calculator.remaining_quantity(detail)) - (line&.subtotal || 0))
    end
  end

  # 元の会計の支払比率で按分する（端数は残額がいちばん多い手段に寄せる）
  def proportional(total)
    return {} if total.zero?

    methods = @remaining_paid.select { |_, amount| amount.positive? }.sort_by { |_, amount| amount }
    return { @sale.payment_method => total } if methods.empty?

    sum = methods.sum(&:last)
    left = total
    methods.each_with_index.to_h do |(method, amount), index|
      share = index == methods.size - 1 ? left : [ Rational(total * amount, sum).round, left ].min
      left -= share
      [ method, share ]
    end
  end

  def validated(rows)
    unless rows.sum { |p| p[:amount].to_i } == @net_total && rows.all? { |p| p[:amount].to_i >= 0 }
      raise RefundCalculator::Error, "返金の内訳の合計が返金額と一致しません"
    end

    amounts = rows.group_by { |p| PaymentMethods::VALUES.key(p[:method].to_i)&.to_s }
                  .transform_values { |group| group.sum { |p| p[:amount].to_i } }
    amounts.each do |method, amount|
      # カード等への返金は元の支払額まで。現金での返金は、決済端末で取消できない場合のために上限を設けない
      if method.nil? || (method != "cash" && amount > @remaining_paid.fetch(method, 0))
        raise RefundCalculator::Error, "返金方法または返金額が元の会計の支払いと一致しません"
      end
    end
    amounts
  end

  # 現金以外は「残っている支払額 − お客様に返す額」を引き継ぎ、残りを現金にする
  def payments_for_new_sale
    left = @new_total
    amounts = @remaining_paid.except("cash").to_h do |method, amount|
      share = (amount - @net_payments.fetch(method, 0)).clamp(0, left)
      left -= share
      [ method, share ]
    end
    amounts.merge("cash" => left)
  end

  def main_method
    methods = @new_payments.select { |_, amount| amount.positive? }.keys
    methods.include?("cash") || methods.empty? ? "cash" : methods.first
  end

  def reference_for(method)
    @requested&.find { |p| PaymentMethods::VALUES.key(p[:method].to_i)&.to_s == method }&.dig(:external_reference).presence&.slice(0, 100)
  end

  def create_detail!(sale, kept, employee, pos_token)
    original = kept.saledetail
    detail = sale.saledetails.create!(
      original.attributes.symbolize_keys.slice(:product_id, :product_name, :tax_rate, :tax_type, :service_type, :options,
                                               :cost_price, :weight_grams, :original_unit_price, :discount_reason, :promotion_name)
              .merge(quantity: kept.quantity, subtotal: kept.subtotal, unit_price: kept.subtotal / kept.quantity,
                     discount_amount: original.discount_amount * kept.quantity / original.quantity,
                     tax_amount: @tax.line_tax(kept.subtotal, original.tax_rate, original.tax_type))
    )
    if original.product
      StoreStock.adjust!(store: sale.store, product: original.product, change: -kept.quantity, reason: "sale",
                         employee: employee, pos_token: pos_token, sale: sale)
    end
    ReceiptDocument.line(code: original.product&.code,
                         name: ReceiptDocument.line_name(detail.product_name, detail.options.map { |o| o["name"] }, detail.eat_in?),
                         quantity: detail.quantity, unit_price: detail.unit_price, subtotal: detail.subtotal,
                         tax_rate: detail.tax_rate, weight_grams: detail.weight_grams)
  end

  def apply_loyalty!(sale, payments)
    customer = sale.customer
    return unless customer

    # 付けたポイントを使い切っていて取り消せなかった分は、付け直すポイントから引く
    reversed = -PointTransaction.where(sale: @sale, kind: :reversed).sum(:points)
    shortfall = [ @sale.points_earned - reversed, 0 ].max
    Loyalty.apply_sale!(sale, payments, visit: false)
    customer.add_points!(-shortfall, kind: :reversed, sale: sale, floor: true)
  end
end
