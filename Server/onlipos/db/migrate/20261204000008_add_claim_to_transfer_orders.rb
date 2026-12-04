# ホスト機が受け取った転送を、会計が終わるまで残す（受け取ったあとにやめても消えない）
class AddClaimToTransferOrders < ActiveRecord::Migration[8.1]
  def change
    add_column :transfer_orders, :claimed_at, :datetime
    add_reference :transfer_orders, :claimed_by_pos_token, foreign_key: { to_table: :pos_tokens, on_delete: :nullify }
  end
end
