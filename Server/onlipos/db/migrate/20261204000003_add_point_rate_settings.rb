# 商品ごとのポイント率（%。空欄はアカウントの「何円で1ポイント」）と、ポイントを税込・税抜のどちらの金額に付けるか
class AddPointRateSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :products, :point_rate, :decimal, precision: 5, scale: 2
    add_column :users, :point_basis, :integer, null: false, default: 0
  end
end
