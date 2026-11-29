# 企業総合管理システム EMSPFMC との連携設定（契約アカウントごとに1つ）。
# - 従業員: EMSPFMC の従業員（/api/v1/people）を OnLiPos の従業員へ取り込む（EMSPFMC が原本）
# - 勤怠: POS で打刻した出勤・休憩・退勤を EMSPFMC の勤怠（attendance プラグイン）へ送る
# どちらを使うかは管理画面（EMSPFMC 連携）で選ぶ。
class EmspfmcIntegration < ApplicationRecord
  include Auditable

  # EMSPFMC の API キーに必要なスコープ
  REQUIRED_SCOPES = { "people:read" => "従業員の取り込み", "attendance:manage" => "勤怠の送信" }.freeze
  EMPLOYEE_SYNC_INTERVAL = 1.hour
  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  belongs_to :user

  validates :attendance_source, format: { with: /\A[a-z0-9][a-z0-9_-]{0,15}\z/, message: "は英小文字・数字・-・_ の16文字以内にしてください" }
  validates :base_url, length: { maximum: 500 }
  validate :base_url_must_be_valid
  validate { errors.add(:api_key, "を入力してください") if enabled && api_key_ciphertext.blank? }
  validate { errors.add(:org_unit_ids, "は EMSPFMC の部署ID（UUID）を入力してください") if org_unit_ids.any? { |id| !id.match?(UUID) } }

  scope :active, -> { where(enabled: true) }

  def self.for(account) = find_or_initialize_by(user: account)

  def api_key
    api_key_ciphertext.present? ? encryptor.decrypt_and_verify(api_key_ciphertext) : nil
  rescue ActiveSupport::MessageVerifier::InvalidSignature, ActiveSupport::MessageEncryptor::InvalidMessage
    nil
  end

  def api_key=(value)
    self.api_key_ciphertext = value.present? ? encryptor.encrypt_and_sign(value.to_s.strip) : nil
  end

  # 管理画面では改行・カンマ区切りで入力する
  def org_unit_ids_text = org_unit_ids.join("\n")
  def org_unit_ids_text=(text)
    self.org_unit_ids = text.to_s.split(/[\s,、]+/).map(&:strip).reject(&:blank?).map(&:downcase).uniq
  end

  def employees_enabled? = enabled && sync_employees
  def attendance_enabled? = enabled && sync_attendance
  def employee_sync_due? = employees_enabled? && (last_employee_sync_at.nil? || last_employee_sync_at < EMPLOYEE_SYNC_INTERVAL.ago)

  def client = EmspfmcClient.new(base_url, api_key)

  # 打刻のあとに勤怠の送信を予約する（連携していなければ何もしない）
  def self.after_punch(account)
    integration = active.find_by(user: account)
    EmspfmcSyncJob.perform_later(integration.id, "attendance") if integration&.attendance_enabled?
  rescue => e
    Rails.logger.error "[EMSPFMC] enqueue failed: #{e.class} #{e.message}"
  end

  # 接続の確認。スコープごとに使えるかを返す（{ "people:read" => [true, "OK"], ... }）
  def check_connection
    results = {}
    results["people:read"] = probe { client.get("/api/v1/people", limit: 1) }
    # 空の取り込みは本文の検査で 422 になる。422 なら認証・スコープ・プラグインは揃っている
    results["attendance:manage"] = probe(ok_status: 422) { client.post("/api/v1/ext/attendance/punches/import", { source: attendance_source, punches: [] }) }
    results
  end

  def record_success(result)
    update_columns(last_result: result, last_error: nil, last_error_at: nil, updated_at: Time.current)
  end

  def record_error(message)
    update_columns(last_error: message.to_s.truncate(250), last_error_at: Time.current, updated_at: Time.current)
  end

  def audit_name = "EMSPFMC 連携"

  private

  def probe(ok_status: nil)
    yield
    [ true, "使えます" ]
  rescue EmspfmcClient::Error => e
    return [ true, "使えます" ] if ok_status && e.status == ok_status

    message = case e.status
    when 401 then "API キーが正しくないか、失効しています"
    when 403 then "API キーにこのスコープがありません"
    when 404 then "見つかりません（勤怠プラグインが無効か、URL が違います）"
    else e.message
    end
    [ false, message ]
  end

  def encryptor
    key = Rails.application.key_generator.generate_key("onlipos/emspfmc/api_key", ActiveSupport::MessageEncryptor.key_len)
    ActiveSupport::MessageEncryptor.new(key)
  end

  def base_url_must_be_valid
    if base_url.blank?
      errors.add(:base_url, "を入力してください") if enabled
      return
    end
    uri = URI.parse(base_url)
    allowed = uri.is_a?(URI::HTTPS) || (uri.is_a?(URI::HTTP) && EmspfmcClient.private_network_allowed?)
    errors.add(:base_url, "は https:// で始まるURLを指定してください") unless allowed && uri.host.present? && uri.userinfo.nil? && uri.query.nil?
  rescue URI::InvalidURIError
    errors.add(:base_url, "が不正です")
  end
end
