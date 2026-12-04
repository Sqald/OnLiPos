require "test_helper"

# 量り売りの値付けラベル（価格を埋め込んだインストアコード）の読み方
class InstoreBarcodeTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(login_name: "instore", email: "instore@example.com", password: "Password1!", password_confirmation: "Password1!",
                         first_name: "a", last_name: "b", user_type: :individual, confirmed_at: Time.current,
                         instore_barcode_enabled: true)
    @reader = InstoreBarcode.new(@user)
  end

  test "先頭の番号・品番・価格に分け、チェックデジットを確かめる" do
    label = @reader.parse("2001234003988")
    assert_equal [ "20", "01234", 398 ], label.to_h.values_at(:prefix, :item_code, :price)
    assert_nil @reader.parse("2001234003989"), "チェックデジット違い"
    assert_nil @reader.parse("4901234003985"), "お店の番号ではない"
    assert_nil @reader.parse("200123400398")
    @user.instore_barcode_enabled = false
    assert_nil @reader.parse("2001234003988")
  end

  test "先頭の番号の書き方と品番の桁数" do
    assert_equal %w[02 20 21 22 23 24 25 26 27 28 29], InstoreBarcode.prefixes("02,20-29").sort
    assert_equal %w[290 21], InstoreBarcode.prefixes("21, 290")
    @user.update!(instore_barcode_prefixes: "290", instore_barcode_item_digits: 5)
    label = @reader.parse("2901234005008")
    assert_equal [ "290", "12340", 500 ], label.to_h.values_at(:prefix, :item_code, :price)

    @user.instore_barcode_prefixes = "abc"
    assert_not @user.valid?
    @user.instore_barcode_prefixes = "02"
    @user.instore_barcode_item_digits = 8
    assert_not @user.valid?
  end

  test "品番の商品を探し、商品の税区分に合わせて単価にする" do
    meat = @user.products.create!(code: "1234", name: "豚こま", price: 0, tax_rate: 8)
    label = @reader.parse("2001234003988")
    assert_equal meat, @reader.find_product(label, @user.products)
    assert_equal 398, @reader.unit_price(label, meat, 8)

    # 税込のラベル → 税抜の商品（切り捨て）: 398 × 100 / 108 = 368.5…
    meat.update!(tax_type: :exclusive)
    assert_equal 368, @reader.unit_price(label, meat, 8)
    # 税抜のラベル → 税込の商品: 398 × 1.08 = 429.84
    @user.instore_price_tax_included = false
    meat.update!(tax_type: :inclusive)
    assert_equal 429, @reader.unit_price(label, meat, 8)
    @user.tax_rounding_method = :round_half_up
    assert_equal 430, @reader.unit_price(label, meat, 8)
  end
end
