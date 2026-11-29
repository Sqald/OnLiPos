# EMSPFMC（企業総合管理システム）との連携の設定（契約者のみ）。
# 連携するか、従業員の取り込み・勤怠の送信のどちらを使うかをここで選ぶ。
class Dashboard::EmspfmcIntegrationsController < Dashboard::BaseController
  requires_role read: "owner", write: "owner"
  before_action :require_recent_authentication, only: [ :update ]
  before_action :set_integration

  def show
  end

  def update
    @integration.assign_attributes(integration_params)
    if @integration.save
      EmspfmcSyncJob.perform_later(@integration.id, "all") if @integration.enabled
      notice = @integration.enabled ? "保存しました。同期を始めます（結果はこの画面に表示されます）。" : "保存しました。連携は止まっています。"
      redirect_to dashboard_emspfmc_integration_path, notice: notice, status: :see_other
    else
      render :show, status: :unprocessable_entity
    end
  end

  # 接続とスコープの確認
  def check
    return redirect_to(dashboard_emspfmc_integration_path, alert: "先に URL と API キーを保存してください。", status: :see_other) unless @integration.persisted? && @integration.api_key.present?

    @checks = @integration.check_connection
    render :show
  end

  # 今すぐ同期する
  def sync
    unless @integration.persisted? && @integration.enabled
      return redirect_to dashboard_emspfmc_integration_path, alert: "連携が有効になっていません。", status: :see_other
    end

    EmspfmcSyncJob.perform_later(@integration.id, "all")
    redirect_to dashboard_emspfmc_integration_path, notice: "同期を予約しました。しばらくしてから画面を更新してください。", status: :see_other
  end

  private

  def set_integration
    @integration = EmspfmcIntegration.for(current_account)
  end

  def integration_params
    p = params.require(:emspfmc_integration).permit(:enabled, :base_url, :api_key, :sync_employees, :create_employees, :org_unit_ids_text,
                                                    :sync_attendance, :attendance_source)
    p.delete(:api_key) if p[:api_key].blank? # 空欄なら今の API キーのまま
    p
  end
end
