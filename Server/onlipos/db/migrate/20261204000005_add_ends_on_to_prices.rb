# 店舗価格の期限（この日まで。過ぎたら基本価格に戻る）
class AddEndsOnToPrices < ActiveRecord::Migration[8.1]
  def change
    add_column :prices, :ends_on, :date
    add_index :prices, :ends_on, where: "ends_on IS NOT NULL"
  end
end
