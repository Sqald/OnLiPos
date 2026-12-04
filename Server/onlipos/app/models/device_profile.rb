# 端末の一括設定。OnLiPosOS の端末が同期のときに受け取り、Wi-Fi（WPA2 / 802.1X）・有線の 802.1X・
# VPN（WireGuard）・客用表示を自動で設定する。店舗に割り当てると、その店舗の端末すべてに配る
# （端末ごとの割り当てがあればそちらを使う）。
#
# パスワードと VPN の設定は暗号化して保存し、端末の認証トークンを持つ端末にだけ渡す。
class DeviceProfile < ApplicationRecord
  include Auditable

  belongs_to :user
  has_many :stores, dependent: :nullify
  has_many :pos_tokens, dependent: :nullify

  enum :wifi_security, { open: 0, psk: 1, eap: 2 }, prefix: :wifi
  # 2つ目の画面の客用表示: 端末の設定のまま / 出す / 出さない
  enum :customer_display, { keep: 0, on: 1, off: 2 }, prefix: :display

  EAP_METHODS = %w[peap ttls].freeze
  SECRET_KEYS = %w[wifi_password eap_password wireguard_config].freeze

  validates :name, presence: true, length: { maximum: 40 }
  validates :wifi_ssid, length: { maximum: 32 }
  validates :eap_method, inclusion: { in: EAP_METHODS }
  validates :wifi_password, length: { in: 8..63 }, if: -> { wifi_ssid.present? && wifi_psk? }
  validates :eap_identity, presence: true, if: -> { (wifi_ssid.present? && wifi_eap?) || wired_8021x }
  validates :eap_password, presence: true, if: -> { (wifi_ssid.present? && wifi_eap?) || wired_8021x }
  validate :wireguard_config_must_be_valid, if: :vpn_enabled

  SECRET_KEYS.each do |key|
    define_method(key) { secrets[key] }
    define_method("#{key}=") do |value|
      # 空欄で送られたときは今の値を残す（画面に秘密を出さないため）
      return if value.blank?

      self.secrets = secrets.merge(key => value.to_s)
    end
  end

  def secrets
    return {} if secrets_ciphertext.blank?

    JSON.parse(encryptor.decrypt_and_verify(secrets_ciphertext))
  rescue ActiveSupport::MessageVerifier::InvalidSignature, ActiveSupport::MessageEncryptor::InvalidMessage, JSON::ParserError
    {}
  end

  def secrets=(hash)
    self.secrets_ciphertext = encryptor.encrypt_and_sign(hash.slice(*SECRET_KEYS).to_json)
  end

  # 端末が設定し直すかどうかを決める値（内容が変わると変わる）
  def version = Digest::SHA256.hexdigest(payload_without_version.to_json).first(16)

  # 端末に渡す内容
  def payload = payload_without_version.merge(version: version)

  private

  def payload_without_version
    wifi = if wifi_ssid.present?
      { ssid: wifi_ssid, hidden: wifi_hidden, security: wifi_security, password: (wifi_password if wifi_psk?) }.compact
    end
    eap = if (wifi_ssid.present? && wifi_eap?) || wired_8021x
      { method: eap_method, identity: eap_identity, password: eap_password,
        anonymous_identity: eap_anonymous_identity.presence, domain: eap_domain.presence }.compact
    end
    {
      name: name, wifi: wifi, eap: eap, wired_8021x: wired_8021x,
      vpn: (vpn_enabled ? { type: "wireguard", config: wireguard_config } : nil),
      customer_display: customer_display
    }
  end

  def wireguard_config_must_be_valid
    config = wireguard_config.to_s
    unless config.include?("[Interface]") && config.include?("[Peer]") && config.match?(/^\s*PrivateKey\s*=/)
      errors.add(:wireguard_config, "は WireGuard の設定（[Interface] と [Peer]、PrivateKey を含むもの）を貼り付けてください")
    end
    errors.add(:wireguard_config, "が長すぎます") if config.bytesize > 8.kilobytes
  end

  def encryptor
    key = Rails.application.key_generator.generate_key("onlipos/device_profiles/secrets", ActiveSupport::MessageEncryptor.key_len)
    ActiveSupport::MessageEncryptor.new(key)
  end
end
