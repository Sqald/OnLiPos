# カテゴリの階層（親カテゴリ）。レジの一覧で、大分類 → 小分類 とたどって商品を選べるようにする
class AddParentToProductCategories < ActiveRecord::Migration[8.1]
  def change
    add_reference :product_categories, :parent, foreign_key: { to_table: :product_categories, on_delete: :nullify }
  end
end
