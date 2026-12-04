# ホスト・クライアントモード用API。クライアント機のカート内容をホスト機へ転送し、
# ホスト機がそれを取得（destroy）して会計処理を引き継ぐ。
class Api::V1::TransferOrdersController < Api::V1::BaseController
  include EmployeePermissionAuthorizable

  # 受け取ったまま会計されない転送は、この時間がたつと一覧に戻す
  CLAIM_TIMEOUT = 30.minutes
  # 受け取られない転送は、この時間がたつと消す
  EXPIRES_IN = 1.day

  # GET /api/v1/transfer_orders
  # ホスト待ち受け用：店舗内の未処理転送注文一覧（アイテム詳細なし）
  def index
    store_transfers.where(created_at: ...EXPIRES_IN.ago).delete_all
    transfers = store_transfers.where("claimed_at IS NULL OR claimed_at < ?", CLAIM_TIMEOUT.ago).order(created_at: :asc)
    render json: {
      success: true,
      transfer_orders: transfers.map { |t|
        {
          id:            t.id,
          operator_name: t.operator_name,
          operator_id:   t.operator_id,
          total_amount:  t.total_amount,
          item_count:    t.items.size,
          table_number:  t.table_number,
          created_at:    t.created_at.iso8601
        }
      }
    }
  end

  # POST /api/v1/transfer_orders
  # クライアント機がカート内容をサーバーに転送する
  # 担当者は申告ではなく、この端末でPIN認証した従業員だけを受け付け、名前はサーバーの従業員情報を使う
  def create
    employee = require_store_employee!(params.dig(:transfer_order, :operator_id))
    return unless employee
    return render_approval_required("sale") unless operator_logged_in?(employee)

    transfer = @current_pos.store.transfer_orders.build(transfer_params.merge(operator_name: employee.name, operator_id: employee.id))
    transfer.items = cart_items(params.dig(:transfer_order, :items))

    if transfer.save
      render json: { success: true, id: transfer.id }, status: :created
    else
      render json: { success: false, errors: transfer.errors.full_messages },
             status: :unprocessable_entity
    end
  end

  # DELETE /api/v1/transfer_orders/:id
  # ホスト機が転送注文を受け取る。claim=1 なら受け取り中の印を付けて残し（会計が終わったら complete で消す）、
  # なければ以前の端末のために受け取りと同時に消す
  def destroy
    transfer = store_transfers.find_by(id: params[:id])

    if transfer.nil?
      render json: { success: false, error: "転送注文が見つかりません" }, status: :not_found
      return
    end

    payload = nil
    begin
      transfer.with_lock do
        payload = {
          id:            transfer.id,
          operator_name: transfer.operator_name,
          operator_id:   transfer.operator_id,
          total_amount:  transfer.total_amount,
          table_number:  transfer.table_number,
          items:         transfer.items
        }
        if params[:claim].present?
          if transfer.claimed_at && transfer.claimed_at >= CLAIM_TIMEOUT.ago && transfer.claimed_by_pos_token_id != @current_pos.id
            payload = :taken
          else
            transfer.update!(claimed_at: Time.current, claimed_by_pos_token_id: @current_pos.id)
          end
        else
          transfer.destroy!
        end
      end
    rescue ActiveRecord::RecordNotFound
      render json: { success: false, error: "転送注文が見つかりません" }, status: :not_found
      return
    end

    return render json: { success: false, error: "ほかの端末が受け取っています" }, status: :conflict if payload == :taken

    render json: { success: true, transfer_order: payload }
  end

  # POST /api/v1/transfer_orders/:id/complete — 受け取った転送の会計が終わったので消す
  def complete
    store_transfers.where(id: params[:id], claimed_by_pos_token_id: @current_pos.id).delete_all
    render json: { success: true }
  end

  # POST /api/v1/transfer_orders/:id/release — 会計をやめたので、ほかの端末が受け取れるように戻す
  def release
    store_transfers.where(id: params[:id], claimed_by_pos_token_id: @current_pos.id).update_all(claimed_at: nil, claimed_by_pos_token_id: nil)
    render json: { success: true }
  end

  private

  def store_transfers = @current_pos.store.transfer_orders

  # create アクション用のストロングパラメータ（items は cart_items で検査する）
  def transfer_params
    params.require(:transfer_order).permit(:operator_name, :operator_id, :total_amount, :table_number)
  end
end
