# レシートの記録（ReceiptDocument）を、印字する行に並べる。
# 端末の receipt_layout.dart と同じ結果になること（test/fixtures/files/receipt_layouts.json で両方を確認する）。
module ReceiptLayout
  # align: 0 左 / 1 中央 / 2 右、size: 0 標準 / 1 縦倍 / 2 横倍 / 3 縦横倍。qr があれば QRコード
  Line = Struct.new(:text, :align, :bold, :size, :qr, keyword_init: true) do
    def as_json(*) = { "text" => text, "align" => align, "bold" => bold, "size" => size, "qr" => qr }
  end

  RULE = ("-" * 32).freeze

  module_function

  def lines(document, reprint: false)
    case document["kind"]
    when "sale" then sale(document, reprint)
    when "refund" then refund(document, reprint)
    else []
    end
  end

  def text(document) = lines(document).map { |l| l.qr ? "[QR] #{l.qr}" : l.text }.join("\n")

  def sale(d, reprint)
    out = header(d, "領 収 書", reprint)
    out << line("登録番号: #{d['invoice_number']}") if d["invoice_number"].present?
    out << line(d["note"], bold: true) if d["note"].present?
    out.push(rule, line)
    d["lines"].each { |l| out.concat(item(l)) }
    out.push(line, rule)
    d["discounts"].each { |x| out << line("#{x['name']}  -#{yen(x['amount'])}", align: 2) }
    out << line("税抜小計  #{yen(d['subtotal_ex_tax'])}", align: 2)
    out << line("消費税  #{yen(d['tax_amount'])}", align: 2)
    out << line("合計  #{yen(d['total_amount'])}", align: 2, size: 3, bold: true)
    out.concat(tax_lines(d))
    out << line
    d["payments"].each { |p| out << line("#{payment_label(p['method'])}  #{yen(p['amount'])}", align: 2) }
    if d["tendered"]
      out << line("お預かり  #{yen(d['tendered'])}", align: 2)
      out << line("お釣り  #{yen(d['change'])}", align: 2, size: 1, bold: true)
    end
    out.push(line, rule)
    out << line("※は軽減税率の対象です", align: 1) if d["lines"].any? { |l| reduced?(l) }
    footer = d["footer"].to_s.split("\n").map(&:strip).reject(&:empty?)
    footer.each { |f| out << line(f, align: 1) }
    out << line("今回ポイント #{d['points_earned']} / 残高 #{d['points_balance']}", align: 1) if d["points_balance"]
    out.concat(coupon(d["issued_coupon"])) if d["issued_coupon"]
    out << line("ご利用ありがとうございます", align: 1)
    if d["receipt_url"].present?
      out.push(line("電子レシート", align: 1), qr(d["receipt_url"]), line, line("返品用", align: 1))
    end
    out.push(qr(d["receipt_number"]), line(d["receipt_number"], align: 1))
  end

  def refund(d, reprint)
    out = header(d, "返品レシート", reprint)
    out << line("登録番号: #{d['invoice_number']}") if d["invoice_number"].present?
    out << line("元のレシート: #{d['original_receipt_number']}")
    out << line("元の取引日: #{time(d['original_issued_at']).slice(0, 10)}")
    out.push(rule, line)
    d["lines"].each { |l| out.concat(item(l)) }
    out.push(line, rule)
    out << line("返金合計  #{yen(d['total_amount'])}", align: 2, size: 3, bold: true)
    out.concat(tax_lines(d))
    out << line
    d["payments"].each { |p| out << line("返金 #{payment_label(p['method'])}  #{yen(p['amount'])}", align: 2) }
    out.push(line, rule)
    out << line("※は軽減税率の対象です", align: 1) if d["lines"].any? { |l| reduced?(l) }
    out << line("ご利用ありがとうございます", align: 1)
    out.push(qr(d["receipt_number"]), line(d["receipt_number"], align: 1))
  end

  def header(d, title, reprint)
    out = [ line(d["store_name"], align: 1, size: 3, bold: true), line, line(title, align: 1, size: 1) ]
    out << line("（再印字）", align: 1, bold: true) if reprint
    out.push(rule, line("日時: #{time(d['issued_at'])}"), line("No: #{d['receipt_number']}"))
  end

  def item(l)
    title = [ l["code"].presence, l["name"] ].compact.join("  ")
    title += " ※" if reduced?(l)
    price =
      if l["weight_grams"]
        "#{l['weight_grams']}g (100gあたり#{yen(l['unit_price'])})"
      elsif l["original_unit_price"]
        "#{l['quantity']} x #{yen(l['original_unit_price'])} → #{yen(l['unit_price'])}"
      else
        "#{l['quantity']} x #{yen(l['unit_price'])}"
      end
    out = [ line(title, bold: true), line("#{price}  = #{yen(l['subtotal'])}", align: 2) ]
    if l["original_unit_price"]
      out << line(l["discount_reason"].present? ? "[値引: #{l['discount_reason']}]" : "[値引]", align: 2)
    end
    out
  end

  # 自動発行したクーポン。コードは QR でも読める
  def coupon(c)
    out = [ rule, line("次回使えるクーポン", align: 1, bold: true), line(c["name"], align: 1),
            line(c["benefit"], align: 1, size: 3, bold: true) ]
    out << line(c["condition"], align: 1) if c["condition"].present?
    out.push(line("有効期限 #{c['ends_on']} まで", align: 1), qr(c["code"]), line(c["code"], align: 1), rule)
  end

  def tax_lines(d)
    return [] if d["tax_breakdown"].empty?

    [ line ] + d["tax_breakdown"].map do |b|
      text =
        case b["tax_type"]
        when 2 then "非課税対象  #{yen(b['taxable_amount'])}"
        else "#{b['tax_rate']}%対象  #{yen(b['taxable_amount'])} (#{b['tax_type'] == 1 ? '外税' : '内税'} #{yen(b['tax_amount'])})"
        end
      line(text, align: 2)
    end
  end

  def reduced?(l) = l["tax_rate"].to_i.between?(1, 9)

  def payment_label(code) = PaymentMethods::LABELS_BY_CODE.fetch(code.to_s, "その他")

  def yen(amount)
    value = amount.to_i
    "#{'-' if value.negative?}¥#{value.abs.to_s.gsub(/(\d)(?=(\d{3})+$)/, '\\1,')}"
  end

  def time(iso) = iso.present? ? Time.zone.parse(iso).strftime("%Y-%m-%d %H:%M:%S") : ""

  def line(text = "", align: 0, bold: false, size: 0) = Line.new(text: text, align: align, bold: bold, size: size)
  def rule = line(RULE, align: 1)
  def qr(data) = Line.new(text: "", align: 1, bold: false, size: 0, qr: data)
end
