# 商品分類（User単位で管理し、表示順 display_order を持つ）
class ProductCategory < ApplicationRecord
  include Auditable
  belongs_to :user
  has_many :products, foreign_key: :product_category_id, dependent: :nullify
  # 階層（大分類 → 小分類）。親を消すと子は一番上の段になる
  belongs_to :parent, class_name: "ProductCategory", optional: true
  has_many :children, class_name: "ProductCategory", foreign_key: :parent_id, dependent: :nullify, inverse_of: :parent

  MAX_DEPTH = 4

  validates :name, presence: true, uniqueness: { scope: :user_id }
  validates :display_order, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :parent_must_be_valid

  # 上から順の名前（例: 食品 > 精肉 > 豚肉）
  def path_names
    names = []
    node = self
    seen = []
    while node && !seen.include?(node.id)
      seen << node.id
      names.unshift(node.name)
      node = node.parent
    end
    names
  end

  def full_name = path_names.join(" > ")

  private

  def parent_must_be_valid
    return if parent.nil?
    return errors.add(:parent, "が見つかりません") if parent.user_id != user_id

    depth = 1
    node = parent
    while node
      return errors.add(:parent, "に自分や自分の下のカテゴリは選べません") if node.id == id && id
      depth += 1
      return errors.add(:parent, "は#{MAX_DEPTH}段までにしてください") if depth > MAX_DEPTH

      node = node.parent
    end
  end
end
