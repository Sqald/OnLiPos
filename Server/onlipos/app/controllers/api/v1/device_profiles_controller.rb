# 端末の一括設定（OnLiPosOS の Wi-Fi・802.1X・VPN・客用表示）を端末に渡し、設定した結果を受け取る
class Api::V1::DeviceProfilesController < Api::V1::BaseController
  # GET /api/v1/device_profile — この端末に割り当てた設定（なければ profile: null）
  def show
    profile = @current_pos.effective_device_profile
    response.set_header("Cache-Control", "no-store")
    render json: { success: true, profile: profile&.payload }
  end

  # POST /api/v1/device_profile/report — 端末が設定した結果（version と、失敗したときの理由）
  def report
    error = params[:error].to_s.strip.slice(0, 200).presence
    @current_pos.update_columns(
      device_profile_version: params[:version].to_s.slice(0, 32).presence,
      device_profile_applied_at: Time.current,
      device_profile_error: error
    )
    render json: { success: true }
  end
end
