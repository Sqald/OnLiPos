# 店舗。User（企業）に属し、POS端末・在庫・売上など店舗単位のデータの起点となる。
class Store < ApplicationRecord
  include Auditable
  # アソシエーション
  belongs_to :user
  # 端末の一括設定（OnLiPosOS の Wi-Fi・VPN など）。この店舗の端末すべてに配る
  belongs_to :device_profile, optional: true
  # 売上・返品は「どこで売れたか」の記録（帳簿）なので、店舗削除で一緒に消さない。
  # 履歴がある店舗は削除できない（他の dependent より先に判定させるため先頭で宣言する）
  has_many :sales, dependent: :restrict_with_error
  has_many :refunds, dependent: :restrict_with_error
  # ジャーナル（レジ開設・精算などの記録）も帳簿のため、残っている店舗は削除できない
  has_many :journal_entries, dependent: :restrict_with_error
  has_many :pos_tokens, dependent: :destroy
  has_many :prices, dependent: :destroy
  has_many :store_stocks, dependent: :destroy
  has_many :stocked_products, through: :store_stocks, source: :product
  has_many :table_orders, dependent: :destroy
  has_many :hold_orders, dependent: :destroy
  has_many :transfer_orders, dependent: :destroy
  has_many :register_sessions, dependent: :destroy
  has_many :cash_movements, dependent: :destroy
  has_many :attendances, dependent: :restrict_with_error
  has_many :reservations, dependent: :delete_all
  has_many :table_codes, dependent: :delete_all
  has_many :kitchen_orders, dependent: :delete_all
  has_many :purchase_orders, dependent: :restrict_with_error
  has_many :stocktakes, dependent: :restrict_with_error
  has_and_belongs_to_many :employees

  delegate :products, to: :user

  # バリデーション
  validates :name, presence: true, uniqueness: { scope: :user_id }
  validates :ascii_name, presence: true, length: { in: 3..16 }, format: { with: /\A[a-zA-Z0-9]+\z/ }, uniqueness: { scope: :user_id, case_sensitive: false }

  # コールバック
  after_create :assign_employees_marked_as_all_stores

  # 厨房画面のURLに使うトークンを作り直す（以前のURLは使えなくなる）
  def rotate_kitchen_display_token! = update!(kitchen_display_token: SecureRandom.urlsafe_base64(24))

  private

  # 「全店舗対応」フラグ(is_all_stores)を持つ従業員を、新規作成された店舗にも自動で割り当てる
  def assign_employees_marked_as_all_stores
    Employee.joins(:stores).where(stores: { user_id: user_id }).where(is_all_stores: true).distinct.each do |employee|
      employee.stores << self unless employee.stores.exists?(id)
    end
  end
end
