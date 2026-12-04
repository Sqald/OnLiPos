# レシートの記録。会計・返品の確定時に1回だけ作り、電子ジャーナルに保存する。
# 端末の印字・再印字・ジャーナル画面・管理画面は、すべてこの記録から同じ内容を出す
# （ReceiptLayout と、端末側の receipt_layout.dart が同じ並びで組み立てる）。
#
# 電子ジャーナルのハッシュ計算に含まれるため、値は整数・文字列・真偽値・nil だけにする。
module ReceiptDocument
  VERSION = 1
  MAX_TENDERED = 100_000_000

  module_function

  # lines / discounts は会計の受付時に組み立てた、割引前の明細と割引
  def sale(sale, lines:, discounts:, tendered: nil, note: nil, receipt_url: nil, issued_coupon: nil)
    cash = sale.sale_payments.select(&:cash?).sum(&:amount)
    tendered = nil unless cash.positive? && tendered.to_i.between?(cash, MAX_TENDERED)
    online = !sale.offline?
    {
      "version" => VERSION,
      "kind" => "sale",
      "store_name" => sale.store.name,
      "receipt_number" => sale.receipt_number,
      "issued_at" => timestamp(sale.sold_at),
      "invoice_number" => sale.user.invoice_registration_number.to_s,
      "note" => note.to_s.strip.slice(0, 40),
      "lines" => lines,
      "discounts" => discounts,
      "subtotal_ex_tax" => sale.subtotal_ex_tax,
      "tax_amount" => sale.tax_amount,
      "total_amount" => sale.total_amount,
      "tax_breakdown" => breakdowns(sale.sale_tax_breakdowns),
      "payments" => payments(sale.sale_payments),
      "tendered" => tendered&.to_i,
      "change" => tendered && tendered.to_i - cash,
      "footer" => sale.user.receipt_footer.to_s,
      # オフライン会計のレシートは端末で先に印字されており、ポイントと電子レシートは載っていない
      "points_earned" => (sale.points_earned if online && sale.customer),
      "points_balance" => (sale.customer.reload.points if online && sale.customer),
      "receipt_url" => (receipt_url if online),
      # 自動発行したクーポン（次回使える）。オフライン会計では発行しない
      "issued_coupon" => (CouponRule.receipt_entry(issued_coupon) if online)
    }
  end

  def refund(refund)
    sale = refund.sale
    {
      "version" => VERSION,
      "kind" => "refund",
      "store_name" => refund.store.name,
      "receipt_number" => refund.refund_receipt_number,
      "issued_at" => timestamp(refund.refunded_at || refund.created_at),
      "invoice_number" => refund.user.invoice_registration_number.to_s,
      "original_receipt_number" => sale.receipt_number,
      "original_issued_at" => timestamp(sale.sold_at || sale.created_at),
      "lines" => refund.refund_details.includes(saledetail: :product).order(:id).map { |d|
        {
          "code" => d.saledetail&.product&.code.to_s, "name" => d.product_name, "quantity" => d.quantity,
          "unit_price" => d.unit_price, "subtotal" => d.subtotal, "tax_rate" => d.tax_rate,
          "weight_grams" => d.saledetail&.weight_grams
        }
      },
      "total_amount" => refund.total_amount,
      "tax_breakdown" => breakdowns(refund.refund_tax_breakdowns),
      "payments" => payments(refund.refund_payments)
    }
  end

  # 明細1行。単価・小計は割引前（値引き後の販売単価）
  def line(code:, name:, quantity:, unit_price:, subtotal:, tax_rate:, original_unit_price: nil, discount_reason: nil, weight_grams: nil)
    discounted = original_unit_price && original_unit_price > unit_price
    {
      "code" => code.to_s, "name" => name, "quantity" => quantity, "unit_price" => unit_price, "subtotal" => subtotal,
      "tax_rate" => tax_rate, "weight_grams" => weight_grams,
      "original_unit_price" => (original_unit_price if discounted),
      "discount_reason" => (discount_reason.presence if discounted)
    }
  end

  # オフライン会計で、端末がすでに印字したレシートの内容（お客様が持っているものと同じ記録を残すため）。
  # 会計と食い違うもの・形式の合わないものは使わない。決まった項目だけを取り出す
  def accept_printed(value, sale)
    value = value.to_unsafe_h if value.respond_to?(:to_unsafe_h)
    return unless value.is_a?(Hash)

    source = value.deep_stringify_keys
    return unless source["kind"] == "sale" && source["receipt_number"] == sale.receipt_number
    return unless source["total_amount"] == sale.total_amount

    lines = printed_rows(source["lines"], %w[quantity unit_price subtotal tax_rate], %w[code name], %w[weight_grams original_unit_price], %w[discount_reason])
    discounts = printed_rows(source["discounts"], %w[amount], %w[name])
    taxes = printed_rows(source["tax_breakdown"], %w[tax_rate tax_type taxable_amount tax_amount], [])
    paid = printed_rows(source["payments"], %w[method amount], [])
    integers = source.values_at("subtotal_ex_tax", "tax_amount")
    optional = source.values_at("tendered", "change")
    return if [ lines, discounts, taxes, paid ].any?(&:nil?) || lines.empty?
    return unless integers.all?(Integer) && optional.all? { |v| v.nil? || v.is_a?(Integer) }

    {
      "version" => VERSION, "kind" => "sale", "store_name" => printed_text(source["store_name"]), "receipt_number" => sale.receipt_number,
      "issued_at" => timestamp(Time.zone.parse(source["issued_at"].to_s) || sale.sold_at),
      "invoice_number" => printed_text(source["invoice_number"]), "note" => printed_text(source["note"], 40), "lines" => lines, "discounts" => discounts,
      "subtotal_ex_tax" => integers[0], "tax_amount" => integers[1], "total_amount" => sale.total_amount, "tax_breakdown" => taxes, "payments" => paid,
      "tendered" => optional[0], "change" => optional[1], "footer" => printed_text(source["footer"], 1000),
      "points_earned" => nil, "points_balance" => nil, "receipt_url" => nil, "issued_coupon" => nil
    }
  rescue ArgumentError
    nil
  end

  MAX_PRINTED_ROWS = 500

  def printed_rows(value, integers, texts, optional_integers = [], optional_texts = [])
    return unless value.is_a?(Array) && value.size <= MAX_PRINTED_ROWS

    value.map do |row|
      return unless row.is_a?(Hash)
      return unless integers.all? { |k| row[k].is_a?(Integer) } && optional_integers.all? { |k| row[k].nil? || row[k].is_a?(Integer) }

      integers.index_with { |k| row[k] }
              .merge(texts.index_with { |k| printed_text(row[k]) })
              .merge(optional_integers.index_with { |k| row[k] })
              .merge(optional_texts.index_with { |k| row[k] && printed_text(row[k]) })
    end
  end

  def printed_text(value, limit = 200) = value.to_s.scrub("").delete("\u0000").slice(0, limit)

  # 電子ジャーナルのエントリのレシート。記録がない以前の会計は、残っているデータから組み立てる
  def for_entry(entry)
    entry.payload["receipt"] || rebuild(entry)
  end

  def rebuild(entry)
    if entry.sale?
      sale = Sale.where(store_id: entry.store_id).find_by(receipt_number: entry.receipt_number)
      sale && rebuild_sale(sale, entry.payload)
    elsif entry.refund?
      refund = Refund.where(store_id: entry.store_id).find_by(refund_receipt_number: entry.receipt_number)
      refund && self.refund(refund).merge("reconstructed" => true)
    end
  end

  # 当時のお預かり・割引の内訳は残っていないため、割引後の明細で表す
  def rebuild_sale(sale, payload)
    lines = sale.saledetails.includes(:product).order(:id).map do |d|
      line(code: d.product&.code, name: line_name(d.product_name, d.options.map { |o| o["name"] }, d.eat_in?),
           quantity: d.quantity, unit_price: d.unit_price, subtotal: d.subtotal, tax_rate: d.tax_rate,
           original_unit_price: d.original_unit_price, discount_reason: d.discount_reason, weight_grams: d.weight_grams)
    end
    document = self.sale(sale, lines: lines, discounts: [])
    # 会員の現在の残高は当時の値ではないため載せない
    document.merge("store_name" => payload["store_name"].presence || sale.store.name, "points_earned" => nil, "points_balance" => nil,
                   "reconstructed" => true)
  end

  def line_name(name, options, eat_in)
    [ name, ("(#{options.join('・')})" if options.any?), ("[店内]" if eat_in) ].compact.join(" ")
  end

  def breakdowns(rows)
    rows.map { |b|
      { "tax_rate" => b.tax_rate, "tax_type" => Saledetail.tax_types[b.tax_type], "taxable_amount" => b.taxable_amount, "tax_amount" => b.tax_amount }
    }.sort_by { |b| [ b["tax_rate"], b["tax_type"] ] }
  end

  def payments(rows)
    rows.sort_by(&:id).map { |p| { "method" => PaymentMethods::VALUES[p.method.to_sym], "amount" => p.amount } }
  end

  def timestamp(time) = time.in_time_zone.change(usec: 0).iso8601
end
