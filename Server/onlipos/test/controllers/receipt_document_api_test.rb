require "test_helper"

# 印字・再印字・ジャーナルが同じ記録から作られること、記録の内容が会計と一致することを確認する
class ReceiptDocumentApiTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(
      login_name: "receipttest", email: "receipttest@example.com", password: "Password1!", password_confirmation: "Password1!",
      first_name: "太郎", last_name: "記録", user_type: :individual, terms_of_service: "1", confirmed_at: Time.current
    )
    @user.update!(receipt_footer: "またのご来店を\nお待ちしています", digital_receipt_enabled: true)
    @store = @user.stores.create!(name: "記録店", ascii_name: "recstore")
    @pos = @store.pos_tokens.create!(name: "POS1", ascii_name: "pos1", password: "PosPass1!", password_confirmation: "PosPass1!")
    @pos.regenerate_token
    @auth = { "Authorization" => "Bearer #{@pos.token}" }
    @emp, @emp2 = %w[E001 E002].map do |code|
      @user.employees.create!(code: code, name: "担当#{code}", pin: "1234").tap do |e|
        e.stores << @store
        %w[refund discount view_journal].each { |p| e.employee_permissions.create!(permission: p) }
      end
    end
    @bread = @user.products.create!(code: "B1", name: "パン", price: 216, tax_rate: 8, eat_in_tax_rate: 10, eat_in_price: 220)
    @mug = @user.products.create!(code: "M1", name: "マグ", price: 1100, tax_rate: 10)
    @meat = @user.products.create!(code: "W1", name: "肉", price: 398, tax_rate: 8, sold_by_weight: true)
  end

  def post_sale(details:, total:, payments: nil, **extra)
    post "/api/v1/sales", params: {
      sale: { total_amount: total }.merge(extra.delete(:sale) || {}), employee_id: @emp.id, details: details,
      payments: payments || [ { method: 0, amount: total } ]
    }.merge(extra), headers: @auth, as: :json
    response.parsed_body
  end

  def detail(product, quantity: 1, price: product.price, **extra)
    { product_id: product.id, product_name: product.name, quantity: quantity, unit_price: price,
      subtotal: price * quantity, tax_rate: product.tax_rate }.merge(extra)
  end

  def approve(permission, *employees)
    tokens = employees.map do |e|
      OperatorApproval.issue!(employee: e, pos_token: @pos, permission: permission).last
    end
    @auth.merge("X-Operator-Approval" => tokens.join(","))
  end

  def journal(id)
    get "/api/v1/journals/#{id}", params: { employee_id: @emp.id }, headers: approve("view_journal", @emp)
    assert_response :ok
    response.parsed_body["entry"]
  end

  test "応答・ジャーナル・APIのレシートが同じ内容になる" do
    data = post_sale(details: [ detail(@bread, quantity: 2), detail(@mug) ], total: 1532, tendered_amount: 2000, receipt_note: "卓 3")
    assert_response :created
    receipt = data["receipt"]
    entry = JournalEntry.sale.last
    assert_equal receipt, entry.payload["receipt"]
    assert_equal receipt, journal(entry.id)["receipt"]
    assert_empty JournalEntry.verify_chain(@pos)

    assert_equal data["receipt_number"], receipt["receipt_number"]
    assert_equal [ 2000, 468, "卓 3" ], receipt.values_at("tendered", "change", "note")
    assert_equal [ { "method" => 0, "amount" => 1532 } ], receipt["payments"]
    assert_equal [ [ 8, 432, 32 ], [ 10, 1100, 100 ] ], receipt["tax_breakdown"].map { |b| b.values_at("tax_rate", "taxable_amount", "tax_amount") }
    assert_equal [ [ "B1", "パン", 2, 216, 432 ], [ "M1", "マグ", 1, 1100, 1100 ] ],
                 receipt["lines"].map { |l| l.values_at("code", "name", "quantity", "unit_price", "subtotal") }
    assert_includes receipt["receipt_url"], "/r/"
  end

  test "店内・量り売り・現金以外の会計も記録する" do
    data = post_sale(
      details: [ detail(@bread, price: 220, tax_rate: 10, service_type: "eat_in"), detail(@meat, subtotal: 1393, weight_grams: 350) ],
      total: 1613, payments: [ { method: 1, amount: 613 }, { method: 3, amount: 1000 } ], tendered_amount: 5000
    )
    assert_response :created, response.body
    receipt = data["receipt"]
    assert_equal [ "パン [店内]", "肉" ], receipt["lines"].pluck("name")
    assert_equal 350, receipt["lines"].last["weight_grams"]
    # 現金を受け取っていない会計に、お預かりは載せない
    assert_nil receipt["tendered"]
    assert_nil receipt["change"]
  end

  test "お預かりが現金の支払額より少ない値は記録しない" do
    [ 100, -1, 10**12, "abc" ].each do |tendered|
      data = post_sale(details: [ detail(@mug) ], total: 1100, tendered_amount: tendered)
      assert_response :created
      assert_nil data["receipt"]["tendered"], tendered.inspect
    end
  end

  test "値引き・小計割引は、割引前の明細と割引の行に分けて記録する" do
    post "/api/v1/sales", params: {
      sale: { total_amount: 1216, order_discount_type: "amount", order_discount_value: 100, order_discount_reason: "常連" },
      employee_id: @emp.id, payments: [ { method: 0, amount: 1216 } ],
      details: [ detail(@mug, price: 1000, original_unit_price: 1100, discount_reason: "展示品"), detail(@bread, quantity: 1), detail(@bread, price: 100) ]
    }, headers: approve("discount", @emp), as: :json
    assert_response :created, response.body
    receipt = response.parsed_body["receipt"]
    assert_equal [ 1000, 1100, "展示品" ], receipt["lines"].first.values_at("subtotal", "original_unit_price", "discount_reason")
    assert_equal [ { "name" => "常連", "amount" => 100 } ], receipt["discounts"]
    assert_equal receipt["total_amount"], receipt["lines"].sum { |l| l["subtotal"] } - 100
  end

  test "セット商品は構成商品ではなくセットの1行で記録する" do
    bundle = @user.product_bundles.create!(code: "SET1", name: "朝食セット", price: 1200)
    [ @bread, @mug ].each { |p| bundle.product_bundle_items.create!(product: p, quantity: 1) }
    data = post_sale(details: [ { bundle_code: "SET1", product_name: "朝食セット", quantity: 2, unit_price: 1200, subtotal: 2400 } ], total: 2400)
    assert_response :created, response.body
    assert_equal [ [ "SET1", "朝食セット", 2, 1200, 2400 ] ],
                 data["receipt"]["lines"].map { |l| l.values_at("code", "name", "quantity", "unit_price", "subtotal") }
  end

  test "0円の会計（全額割引）も登録できる" do
    post "/api/v1/sales", params: {
      sale: { total_amount: 0, payment_method: 0, order_discount_type: "percent", order_discount_value: 100 },
      employee_id: @emp.id, payments: [], details: [ detail(@mug) ]
    }, headers: approve("discount", @emp), as: :json
    assert_response :created, response.body
    assert_equal 0, response.parsed_body["receipt"]["total_amount"]
  end

  test "再送では、はじめの会計のレシートを返す" do
    params = { details: [ detail(@mug) ], total: 1100, tendered_amount: 2000, client_request_id: "11111111-2222-4333-8444-555555555555" }
    first = post_sale(**params)
    again = post_sale(**params, tendered_amount: 5000)
    assert again["duplicate"]
    assert_equal first["receipt"], again["receipt"]
    assert_equal 1, Sale.where(store: @store).count
  end

  test "オフライン会計のレシートには、端末で印字できないものを載せない" do
    customer = @user.customers.create!(code: "C1", name: "会員")
    data = post_sale(details: [ detail(@mug) ], total: 1100, customer_code: customer.code,
                     sale: { receipt_number: "receipttest-recstore-#{@pos.id}-00000001", sold_at: 1.hour.ago.iso8601 })
    assert_response :created, response.body
    assert_nil data["receipt"]["receipt_url"]
    assert_nil data["receipt"]["points_balance"]
    assert_equal Sale.last.sold_at.to_i, Time.zone.parse(data["receipt"]["issued_at"]).to_i
  end

  test "オフライン会計は、端末が印字した内容をそのまま残す" do
    number = "receipttest-recstore-#{@pos.id}-00000001"
    printed = {
      version: 1, kind: "sale", store_name: "記録店", receipt_number: number, issued_at: "2026-11-24T12:34:56+09:00", invoice_number: "", note: "卓 9",
      lines: [ { code: "M1", name: "マグ", quantity: 1, unit_price: 1100, subtotal: 1100, tax_rate: 10, weight_grams: nil, original_unit_price: 1300,
                 discount_reason: "印字した理由", evil: "x" } ],
      discounts: [], subtotal_ex_tax: 1000, tax_amount: 100, total_amount: 1100,
      tax_breakdown: [ { tax_rate: 10, tax_type: 0, taxable_amount: 1100, tax_amount: 100 } ], payments: [ { method: 0, amount: 1100 } ],
      tendered: 2000, change: 900, footer: "", evil: "y", receipt_url: "https://evil.example.com"
    }
    post_sale(details: [ detail(@mug) ], total: 1100, printed_receipt: printed, sale: { receipt_number: number, sold_at: 1.hour.ago.iso8601 })
    assert_response :created, response.body
    receipt = JournalEntry.sale.last.payload["receipt"]
    assert_equal [ "卓 9", 2000, 900 ], receipt.values_at("note", "tendered", "change")
    assert_equal [ 1300, "印字した理由" ], receipt["lines"].first.values_at("original_unit_price", "discount_reason")
    assert_nil receipt["receipt_url"]
    assert_not receipt.key?("evil")
    assert_not receipt["lines"].first.key?("evil")
    assert_empty JournalEntry.verify_chain(@pos)
  end

  test "会計と食い違う・形式の合わない印字内容は使わず、サーバーの記録を残す" do
    base = { kind: "sale", total_amount: 1100, subtotal_ex_tax: 1000, tax_amount: 100, lines: [ { code: "", name: "偽", quantity: 1, unit_price: 1100, subtotal: 1100, tax_rate: 10 } ],
             discounts: [], tax_breakdown: [], payments: [], issued_at: "2026-11-24T12:34:56+09:00" }
    [ { total_amount: 1 }, { receipt_number: "other" }, { lines: [] }, { lines: "x" }, { lines: [ { name: "x" } ] }, { tendered: "1" }, { issued_at: "2026-99-99" } ].each_with_index do |change, i|
      number = "receipttest-recstore-#{@pos.id}-#{(i + 1).to_s.rjust(8, '0')}"
      post_sale(details: [ detail(@mug) ], total: 1100, printed_receipt: base.merge(receipt_number: number).merge(change),
                sale: { receipt_number: number, sold_at: 1.hour.ago.iso8601 })
      assert_response :created, "#{change} #{response.body}"
      assert_equal "マグ", JournalEntry.sale.last.payload["receipt"]["lines"].first["name"], change.inspect
    end
  end

  test "オンライン会計では、端末から送られた印字内容を使わない" do
    data = post_sale(details: [ detail(@mug) ], total: 1100, printed_receipt: { kind: "sale", total_amount: 1100 })
    assert_equal "マグ", data["receipt"]["lines"].first["name"]
  end

  test "端末が先に使った番号はオンライン会計に払い出さず、あとから届くオフライン会計を登録できる" do
    online = post_sale(details: [ detail(@mug) ], total: 1100, local_next_receipt_sequence: 3)
    assert online["receipt_number"].end_with?("-00000003")
    [ 1, 2 ].each do |n|
      post_sale(details: [ detail(@mug) ], total: 1100,
                sale: { receipt_number: "receipttest-recstore-#{@pos.id}-#{n.to_s.rjust(8, '0')}", sold_at: 1.hour.ago.iso8601 })
      assert_response :created, response.body
    end
    # 大きすぎる値・小さい値では進めない
    @pos.reload
    before = @pos.next_receipt_sequence
    post_sale(details: [ detail(@mug) ], total: 1100, local_next_receipt_sequence: before + 100_000)
    assert_equal before + 1, @pos.reload.next_receipt_sequence
  end

  test "返品のレシートも、応答とジャーナルで同じ内容になる" do
    sale = post_sale(details: [ detail(@bread, quantity: 2) ], total: 432)
    post "/api/v1/refunds", params: {
      receipt_number: sale["receipt_number"], employee_ids: [ @emp.id, @emp2.id ],
      details: [ { saledetail_id: Saledetail.last.id, quantity: 1 } ]
    }, headers: approve("refund", @emp, @emp2), as: :json
    assert_response :created, response.body
    receipt = response.parsed_body["receipt"]
    entry = JournalEntry.refund.last
    assert_equal receipt, entry.payload["receipt"]
    assert_equal sale["receipt_number"], receipt["original_receipt_number"]
    assert_equal 216, receipt["total_amount"]
    assert_equal [ { "method" => 0, "amount" => 216 } ], receipt["payments"]
    assert_equal [ [ "B1", 1, 216 ] ], receipt["lines"].map { |l| l.values_at("code", "quantity", "subtotal") }
    assert_empty JournalEntry.verify_chain(@pos)
  end

  test "記録がない以前の会計・返品は、残っているデータから組み立てる" do
    sale = post_sale(details: [ detail(@bread, quantity: 2), detail(@mug) ], total: 1532, tendered_amount: 2000)
    # 以前の形式（印字内容の記録なし）のエントリ
    entry = JournalEntry.create_from_sale!(Sale.last, Sale.last.saledetails, [ { method: 0, amount: 1532 } ])
    assert_not entry.payload.key?("receipt")

    receipt = journal(entry.id)["receipt"]
    assert receipt["reconstructed"]
    assert_equal sale["receipt"].except("tendered", "change", "receipt_url", "note"),
                 receipt.except("tendered", "change", "receipt_url", "note", "reconstructed")
  end

  test "レシート以外の記録にはレシートがない" do
    entry = JournalEntry.create!(user: @user, store: @store, pos_token: @pos, employee: @emp, entry_type: :cash_movement,
                                 printed_at: Time.current, payload: { kind: "misc_in", direction: "in", amount: 500 })
    data = journal(entry.id)
    assert_nil data["receipt"]
    assert_equal 500, data["amount"]
  end
end
