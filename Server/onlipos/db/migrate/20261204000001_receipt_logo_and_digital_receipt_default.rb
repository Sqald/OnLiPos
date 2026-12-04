# 電子レシートは新しいアカウントでは最初は使わない（今あるアカウントの設定はそのまま）。
# レシートの先頭にロゴを印字するかどうかを追加する（ロゴ画像は Active Storage の users.logo）。
class ReceiptLogoAndDigitalReceiptDefault < ActiveRecord::Migration[8.1]
  def change
    change_column_default :users, :digital_receipt_enabled, from: true, to: false
    add_column :users, :receipt_logo_enabled, :boolean, null: false, default: false
  end
end
