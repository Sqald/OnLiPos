# 端末の一括設定が端末に届いたか
module DeviceProfilesHelper
  def device_profile_state(pos)
    profile = pos.effective_device_profile
    return "-" unless profile
    return badge("失敗: #{pos.device_profile_error}", false) if pos.device_profile_error.present?
    return badge("反映済み", true) if pos.device_profile_version == profile.version

    "#{profile.name}（未反映）"
  end
end
