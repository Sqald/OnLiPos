# クーポンの自動発行: 会計が条件を満たしたら、次回使える1回きりのクーポンを作ってレシートに印字する
class CreateCouponRules < ActiveRecord::Migration[8.1]
  def change
    create_table :coupon_rules do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :name, null: false
      t.integer :trigger_min_total, null: false, default: 0
      t.integer :discount_type, null: false, default: 0
      t.integer :discount_value, null: false
      t.integer :min_total, null: false, default: 0
      t.integer :valid_days, null: false, default: 30
      t.date :starts_on
      t.date :ends_on
      t.integer :issued_count, null: false, default: 0
      t.boolean :active, null: false, default: true
      t.timestamps
    end
    add_reference :coupons, :coupon_rule, foreign_key: { on_delete: :nullify }
    add_reference :coupons, :issued_sale, foreign_key: { to_table: :sales, on_delete: :nullify }
  end
end
