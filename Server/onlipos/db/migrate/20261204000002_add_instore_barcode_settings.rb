# 価格を埋め込んだインストアコード（量り売りの値付けラベル）の読み方の設定
class AddInstoreBarcodeSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :instore_barcode_enabled, :boolean, null: false, default: false
    add_column :users, :instore_barcode_prefixes, :string, null: false, default: "02,20-29"
    add_column :users, :instore_barcode_item_digits, :integer, null: false, default: 5
    add_column :users, :instore_price_tax_included, :boolean, null: false, default: true
  end
end
