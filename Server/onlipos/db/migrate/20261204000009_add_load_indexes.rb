# データが多くなったときのための索引
#   - 売上レポート・売上分析（契約全体・営業日で絞る）
#   - 商品の差分同期（更新日時 → id の順に読む）
class AddLoadIndexes < ActiveRecord::Migration[8.1]
  def change
    add_index :sales, [ :user_id, :business_date ]
    add_index :refunds, [ :user_id, :business_date ]
    add_index :products, [ :user_id, :updated_at, :id ]
  end
end
