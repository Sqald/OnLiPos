require "test_helper"

# 印字の並び。端末（Client/onlipos/test/receipt_layout_test.dart）も同じファイルで確認する
class ReceiptLayoutTest < ActiveSupport::TestCase
  FILE = Rails.root.join("test/fixtures/files/receipt_layouts.json")

  JSON.parse(FILE.read).each do |sample|
    test "印字の並び: #{sample['name']}" do
      lines = ReceiptLayout.lines(sample["document"], reprint: sample["reprint"]).map(&:as_json)
      assert_equal sample["lines"], lines
    end
  end

  test "管理画面の表示用の文章" do
    document = JSON.parse(FILE.read).first["document"]
    assert_includes ReceiptLayout.text(document), "合計  ¥#{document['total_amount'].to_s.gsub(/(\d)(?=(\d{3})+$)/, '\\1,')}"
  end
end
