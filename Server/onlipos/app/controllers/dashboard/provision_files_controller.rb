# ゼロタッチ設定ファイル（onlipos-provision.json）の作成。選んだ端末に使い捨ての登録コードを発行し、
# ネットワーク・起動方法と一緒に JSON にしてダウンロードさせる（サーバーにはファイルを残さない）。
class Dashboard::ProvisionFilesController < Dashboard::BaseController
  requires_role read: "manager", write: "manager"

  def new
    @file = ProvisionFile.new(account: current_account, store_id: params[:store_id] || current_account.stores.order(:id).first&.id,
                              server_url: request.base_url)
    load_choices
  end

  def create
    @file = ProvisionFile.new(account: current_account, **file_params)
    # 端末の一括設定の Wi-Fi のパスワードなどを含めるので、一括設定を変えられる人（契約者）だけ
    if @file.wifi_source == "profile" && !role_at_least?("owner")
      @file.wifi_source = "none"
      flash.now[:alert] = "「端末の一括設定」の Wi-Fi を入れられるのは契約者だけです。"
      load_choices
      return render :new, status: :unprocessable_entity
    end

    payload = @file.generate!
    unless payload
      load_choices
      return render :new, status: :unprocessable_entity
    end

    response.set_header("Cache-Control", "no-store")
    send_data JSON.pretty_generate(payload), filename: ProvisionFile::FILENAME, type: "application/json", disposition: "attachment"
  end

  private

  def load_choices
    @stores = current_account.stores.order(:id)
    @terminals = @file.store ? @file.store.pos_tokens.order(:id) : PosToken.none
    @device_profiles = role_at_least?("owner") ? current_account.device_profiles.order(:name) : DeviceProfile.none
  end

  def file_params
    params.require(:provision_file).permit(
      :store_id, :server_url, :os_mode, :wifi_source, :device_profile_id, :wifi_ssid, :wifi_password, :wifi_hidden,
      :ip_method, :ip_interface, :ip_prefix, :ip_gateway, :ip_dns, :expires_in_days, pos_token_ids: [], addresses: {}
    ).to_h.symbolize_keys
  end
end
