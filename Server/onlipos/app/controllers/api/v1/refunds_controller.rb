# frozen_string_literal: true

# 返品・返金APIを扱うコントローラ。
# 元の売上（レシート番号で特定）に対し、明細単位で部分返品できる。
# 不正防止のため従業員2名以上の認証（refund権限）を必須とする。
class Api::V1::RefundsController < Api::V1::BaseController
  # レシート番号で売上を検索（返品対象の会計を表示する用）。自店舗の売上のみ。
  def sale_by_receipt
    receipt_number = params[:receipt_number].to_s.strip
    if receipt_number.blank?
      render json: { success: false, message: "レシート番号を入力してください" }, status: :bad_request
      return
    end

    sale = Sale
      .where(store_id: @current_pos.store_id, user_id: @current_pos.store.user_id)
      .includes(:saledetails, :sale_payments)
      .find_by(receipt_number: receipt_number)

    unless sale
      render json: { success: false, message: "該当する会計が見つかりません" }, status: :not_found
      return
    end

    calculator = RefundCalculator.new(sale)

    details = sale.saledetails.includes(:product).map do |d|
      refundable_qty = calculator.remaining_quantity(d)
      {
        id: d.id,
        product_id: d.product_id,
        product_name: d.product_name,
        product_code: d.product&.code,
        quantity: d.quantity,
        unit_price: d.unit_price,
        subtotal: d.subtotal,
        refunded_quantity: d.quantity - refundable_qty,
        refundable_quantity: refundable_qty,
        # 数量ごとの返金額（1個, 2個, …）。端末はこの額を表示する
        refund_amounts: (1..[ refundable_qty, 200 ].min).map { |q| calculator.line_amount(d, q) }
      }
    end

    payments = sale.sale_payments.map do |p|
      # enum の数値コードを返すことでクライアント側の0:現金/1:カード/2:バーコード決済と揃える
      { method: p.method_before_type_cast, amount: p.amount }
    end

    render json: {
      success: true,
      sale: {
        id: sale.id,
        receipt_number: sale.receipt_number,
        total_amount: sale.total_amount,
        created_at: sale.created_at,
        voided: sale.voided?,
        # 全明細の数量が返品済みの場合のみ true（部分返品後の残数は返品可能）
        refunded: details.all? { |d| d[:refundable_quantity] <= 0 }
      },
      details: details,
      payments: payments
    }, status: :ok
  end

  # POST /api/v1/refunds/quote — 登録せずに、返す金額と支払方法ごとの内訳の初期値を返す
  def quote
    sale = find_store_sale(params[:receipt_number])
    return render(json: { success: false, message: "該当する会計が見つかりません" }, status: :not_found) unless sale
    return render(json: { success: false, message: "取消済みの会計は返品できません" }, status: :unprocessable_entity) if sale.voided?

    details = sale.saledetails.index_by(&:id)
    items = detail_items
    if items.empty? || items.any? { |id, _| !details.key?(id) }
      return render(json: { success: false, message: "返品する明細と数量を指定してください" }, status: :unprocessable_entity)
    end

    plan = RefundPlan.new(sale, items.map { |id, quantity| [ details[id], quantity ] }, reissue: reissue_mode?)
    render json: {
      success: true,
      reissue: plan.reissue?,
      refund_amount: plan.net_total,
      new_total_amount: plan.reissue? ? plan.new_total : nil,
      payments: method_codes(plan.net_payments),
      # 支払方法ごとの返金できる上限（現金は上限なし）
      refundable: method_codes(plan.remaining_paid)
    }
  rescue RefundCalculator::Error => e
    render json: { success: false, message: e.message }, status: :unprocessable_entity
  end

  # 返品・返金を登録。従業員2名以上の認証必須。一個単位で返品可能。
  def create
    receipt_number = params[:receipt_number].to_s.strip
    employee_ids = params[:employee_ids]
    details_param = params[:details]

    # 入力チェック: レシート番号必須
    if receipt_number.blank?
      render json: { success: false, message: "レシート番号を指定してください" }, status: :bad_request
      return
    end

    employees = require_dual_approval!(employee_ids, "refund", action_label: "返品")
    return unless employees

    # 対象の売上を特定（自店舗のもののみ）
    sale = Sale.where(store_id: @current_pos.store_id, user_id: @current_pos.store.user_id)
               .includes(saledetails: :product)
               .find_by(receipt_number: receipt_number)
    unless sale
      render json: { success: false, message: "該当する会計が見つかりません" }, status: :not_found
      return
    end

    if sale.voided?
      render json: { success: false, message: "取消済みの会計は返品できません" }, status: :unprocessable_entity
      return
    end

    unless details_param.is_a?(Array) && details_param.any?
      render json: { success: false, message: "返品明細を1件以上指定してください" }, status: :bad_request
      return
    end

    items = detail_items
    if items.empty?
      render json: { success: false, message: "返品する数量を指定してください" }, status: :bad_request
      return
    end

    saledetails_by_id = sale.saledetails.index_by(&:id)
    sale_detail_ids   = saledetails_by_id.keys

    if items.any? { |saledetail_id, _qty| !sale_detail_ids.include?(saledetail_id) }
      render json: { success: false, message: "無効な明細IDです" }, status: :unprocessable_entity
      return
    end

    # 返品明細の妥当性確認・返金額計算・返品レコード作成・在庫戻しを1トランザクションで行う
    refund = nil
    entry = nil
    reissued = nil
    plan = nil
    ActiveRecord::Base.transaction do
      # ロック取得後に返品済み数量・取消状態を確認し、同時実行でも二重に返金しないようにする
      sale.lock!
      raise RefundCalculator::Error, "取消済みの会計は返品できません" if sale.voided?

      plan = RefundPlan.new(sale, items.map { |id, quantity| [ saledetails_by_id[id], quantity ] },
                            reissue: reissue_mode?, requested: requested_payments)
      result = plan.refund
      breakdowns = result.breakdowns

      unless consume_approvals(employees, "refund", "refund:#{sale.receipt_number}")
        raise RefundCalculator::Error, "担当者の認証がすでに使用されています。もう一度認証してください"
      end

      session = current_register_session
      refund = Refund.create!(
        sale: sale,
        store: sale.store,
        user: sale.user,
        pos_token: @current_pos,
        employee: employees.first,
        # 返金額は内訳の税込対価合計（外税明細は税額を加算した額を返金する）
        total_amount: result.total_amount,
        subtotal_ex_tax: breakdowns.sum(&:amount_ex_tax),
        tax_amount: breakdowns.sum(&:tax_amount),
        register_session: session,
        refunded_at: Time.current,
        business_date: session&.business_date || Date.current
      )

      breakdowns.each do |b|
        refund.refund_tax_breakdowns.create!(
          tax_rate: b.tax_rate,
          tax_type: b.tax_type,
          taxable_amount: b.taxable_amount,
          amount_ex_tax: b.amount_ex_tax,
          tax_amount: b.tax_amount
        )
      end

      result.lines.each do |line|
        refund.refund_details.create!(
          saledetail: line.saledetail,
          product_id: line.saledetail.product_id,
          product_name: line.saledetail.product_name,
          quantity: line.quantity,
          unit_price: line.unit_price,
          subtotal: line.subtotal,
          tax_rate: line.saledetail.tax_rate,
          tax_amount: line.tax_amount
        )
      end

      plan.save_refund_payments!(refund)

      # 在庫は返品された明細・数量分だけ戻す（返金額と在庫の対称性を保つ）
      result.lines.each do |line|
        next unless line.saledetail.product

        StoreStock.adjust!(store: sale.store, product: line.saledetail.product, change: line.quantity, reason: "return",
                           employee: employees.first, pos_token: @current_pos, sale: sale)
      end
      Loyalty.apply_refund!(refund)

      entry = JournalEntry.create_from_refund!(refund, refund.refund_details)

      if plan.reissue?
        reserve_local_receipt_sequence
        reissued = plan.reissue!(pos_token: @current_pos, employee: employees.first, session: session)
      end
    end

    Webhook.publish(sale.user, "refund.created", SalePayload.refund(refund))
    Webhook.publish(sale.user, "sale.created", SalePayload.sale(reissued.first)) if reissued
    render json: {
      success: true,
      refund_id: refund.id,
      refund_receipt_number: refund.refund_receipt_number,
      total_refund_amount: refund.total_amount,
      payments: refund.refund_payments.map { |p| { method: RefundPayment.defined_enums["method"][p.method], amount: p.amount } },
      receipt: entry.payload["receipt"] || entry.payload[:receipt],
      # お客様に返すお金（打ち直しでは、返金額から新しい会計の支払いを引いた額）
      net_payments: method_codes(plan.net_payments),
      new_sale: reissued && {
        receipt_number: reissued.first.receipt_number,
        total_amount: reissued.first.total_amount,
        receipt: reissued.last,
        next_receipt_sequence: @current_pos.reload.next_receipt_sequence
      }
    }, status: :created
  rescue RefundCalculator::Error => e
    render json: { success: false, message: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid, ArgumentError => e
    render json: { success: false, message: e.message }, status: :unprocessable_entity
  end

  private

  def find_store_sale(receipt_number)
    Sale.where(store_id: @current_pos.store_id, user_id: @current_pos.store.user_id)
        .includes(saledetails: :product)
        .find_by(receipt_number: receipt_number.to_s.strip)
  end

  def reissue_mode? = params[:mode].to_s == "reissue"

  # [[saledetail_id, 返品する数量], ...]（数量が0以下の行は除く）
  def detail_items
    Array(params[:details]).map { |d| [ d[:saledetail_id].to_i, d[:quantity].to_i ] }.reject { |_id, quantity| quantity <= 0 }
  end

  # 端末が指定した返金の内訳（なければ nil）
  def requested_payments
    raw = params[:payments]
    return unless raw.is_a?(Array) && raw.any?

    raw.map { |p| p.permit(:method, :amount, :external_reference).to_h.symbolize_keys }
  end

  def method_codes(amounts) = amounts.map { |method, amount| { method: PaymentMethods::VALUES[method.to_sym], amount: amount } }
end
