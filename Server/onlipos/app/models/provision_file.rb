# ゼロタッチ設定ファイル（onlipos-provision.json）。OnLiPosOS の USB メモリの「ONLIPOS-CFG」
# （Raspberry Pi は SD カードの「ONLIPOS-FW」）に置くと、端末がネットワークの設定・サーバーへの登録を自動で行い、
# インストール / USB に保存して起動する。
#
# 端末ごとに使い捨ての登録コード（PosToken#issue_enrollment_code!）を入れる。サーバーには
# コードのダイジェストだけを残し、ファイル（Wi-Fi のパスワードを含む）は保存しない。
# 複数台のファイルは、端末で最初に端末IDを入力し、その端末の内容で設定する。
class ProvisionFile
  include ActiveModel::Model
  include ActiveModel::Attributes

  FORMAT = "onlipos-provision".freeze
  FORMAT_VERSION = 1
  FILENAME = "onlipos-provision.json".freeze
  OS_MODES = %w[install persistent none].freeze
  WIFI_SOURCES = %w[none profile manual].freeze
  IP_METHODS = %w[auto manual].freeze
  IP_INTERFACES = %w[ethernet wifi].freeze
  MAX_TERMINALS = 100

  attribute :store_id, :integer
  attribute :server_url, :string
  attribute :os_mode, :string, default: "install"
  attribute :wifi_source, :string, default: "none"
  attribute :device_profile_id, :integer
  attribute :wifi_ssid, :string
  attribute :wifi_password, :string
  attribute :wifi_hidden, :boolean, default: false
  attribute :ip_method, :string, default: "auto"
  attribute :ip_interface, :string, default: "ethernet"
  attribute :ip_prefix, :integer, default: 24
  attribute :ip_gateway, :string
  attribute :ip_dns, :string
  attribute :expires_in_days, :integer, default: 14

  attr_reader :account
  attr_accessor :pos_token_ids, :addresses

  validates :os_mode, inclusion: { in: OS_MODES }
  validates :wifi_source, inclusion: { in: WIFI_SOURCES }
  validates :ip_method, inclusion: { in: IP_METHODS }
  validates :ip_interface, inclusion: { in: IP_INTERFACES }
  validates :expires_in_days, inclusion: { in: PosToken::ENROLLMENT_TTL_DAYS }
  validate :store_must_be_owned
  validate :terminals_must_be_selected
  validate :server_url_must_be_valid
  validate :wifi_must_be_valid
  validate :ip_must_be_valid

  def initialize(account:, **attrs)
    @account = account
    @pos_token_ids = []
    @addresses = {}
    super(**attrs)
    @pos_token_ids = Array(@pos_token_ids).compact_blank.map(&:to_i).uniq
    @addresses = (@addresses.respond_to?(:to_unsafe_h) ? @addresses.to_unsafe_h : @addresses.to_h).transform_keys(&:to_s)
  end

  def store = @store ||= account.stores.find_by(id: store_id)

  def terminals
    return PosToken.none unless store

    store.pos_tokens.where(id: pos_token_ids).order(:id)
  end

  def device_profile = account.device_profiles.find_by(id: device_profile_id)

  def address_for(pos_token) = addresses[pos_token.id.to_s].to_s.strip

  def dns_list = ip_dns.to_s.split(/[\s,、]+/).compact_blank

  # 登録コードを発行し（選んだ端末の前のファイルは使えなくなる）、ファイルの中身を返す。検証に通らなければ nil
  def generate!
    return unless valid?

    expires_at = expires_in_days.days.from_now
    entries = PosToken.transaction do
      terminals.map do |pos|
        code = pos.issue_enrollment_code!(expires_in_days.days)
        { id: pos.ascii_name, name: pos.name, code: code, address: (address_for(pos) if ip_method == "manual") }.compact
      end
    end
    AuditLog.record("provision_file", target: store, details: { "端末" => terminals.map(&:name).join("、"), "有効期限" => I18n.l(expires_at, format: "%Y/%m/%d %H:%M") })

    {
      format: FORMAT, version: FORMAT_VERSION,
      created_at: Time.current.iso8601, expires_at: expires_at.iso8601,
      server: server_url.to_s.strip.chomp("/"),
      account: account.login_name,
      store: { id: store.ascii_name, name: store.name },
      os: { mode: (os_mode == "none" ? nil : os_mode) },
      network: network_payload,
      terminals: entries
    }
  end

  private

  def network_payload
    wifi = nil
    eap = nil
    wired_8021x = false
    case wifi_source
    when "profile"
      payload = device_profile.payload
      wifi = payload[:wifi]
      eap = payload[:eap]
      wired_8021x = payload[:wired_8021x]
    when "manual"
      wifi = { ssid: wifi_ssid.to_s, hidden: wifi_hidden, security: wifi_password.present? ? "psk" : "open",
               password: wifi_password.presence }.compact
    end
    ipv4 = { interface: ip_interface, method: ip_method }
    ipv4.merge!(prefix: ip_prefix, gateway: ip_gateway.to_s.strip.presence, dns: dns_list).compact! if ip_method == "manual"
    { wifi: wifi, eap: eap, wired_8021x: wired_8021x, ipv4: ipv4 }
  end

  def store_must_be_owned
    errors.add(:store_id, "を選んでください") unless store
  end

  def terminals_must_be_selected
    return unless store

    found = terminals.to_a
    if found.empty?
      errors.add(:pos_token_ids, "を1台以上選んでください")
    elsif found.size != pos_token_ids.size
      errors.add(:pos_token_ids, "にこの店舗の端末ではないものが含まれています")
    elsif found.size > MAX_TERMINALS
      errors.add(:pos_token_ids, "は#{MAX_TERMINALS}台までにしてください")
    elsif (disabled = found.select(&:disabled?)).any?
      errors.add(:pos_token_ids, "に停止中の端末（#{disabled.map(&:name).join('、')}）が含まれています")
    end
  end

  def server_url_must_be_valid
    uri = URI.parse(server_url.to_s.strip)
    errors.add(:server_url, "は https:// で始まる URL を入力してください") unless uri.is_a?(URI::HTTP) && uri.host.present?
  rescue URI::InvalidURIError
    errors.add(:server_url, "は https:// で始まる URL を入力してください")
  end

  def wifi_must_be_valid
    case wifi_source
    when "profile"
      profile = device_profile
      if profile.nil?
        errors.add(:device_profile_id, "を選んでください")
      elsif profile.wifi_ssid.blank? && !profile.wired_8021x
        errors.add(:device_profile_id, "に Wi-Fi・有線の 802.1X の設定がありません")
      end
    when "manual"
      errors.add(:wifi_ssid, "を入力してください") if wifi_ssid.blank?
      errors.add(:wifi_ssid, "は32文字以内で入力してください") if wifi_ssid.to_s.bytesize > 32
      if wifi_password.present? && !wifi_password.length.between?(8, 63)
        errors.add(:wifi_password, "は8〜63文字で入力してください（パスワードのないネットワークは空欄）")
      end
    end
    if ip_interface == "wifi" && ip_method == "manual" && wifi_source == "none"
      errors.add(:ip_interface, "を Wi-Fi にするときは、Wi-Fi の設定も入れてください")
    end
  end

  def ip_must_be_valid
    return unless ip_method == "manual"

    errors.add(:ip_prefix, "は1〜32で入力してください") unless ip_prefix.to_i.between?(1, 32)
    errors.add(:ip_gateway, "は IPv4 のアドレスで入力してください") if ip_gateway.present? && !ipv4?(ip_gateway)
    bad_dns = dns_list.reject { |d| ipv4?(d) }
    errors.add(:ip_dns, "に IPv4 ではないもの（#{bad_dns.join(' ')}）があります") if bad_dns.any?
    return unless store

    seen = {}
    terminals.each do |pos|
      address = address_for(pos)
      if !ipv4?(address)
        errors.add(:addresses, "（#{pos.name}）を IPv4 のアドレスで入力してください")
      elsif seen[address]
        errors.add(:addresses, "（#{pos.name}）が「#{seen[address]}」と同じです")
      else
        seen[address] = pos.name
      end
    end
  end

  def ipv4?(text)
    parts = text.to_s.strip.split(".", -1)
    parts.size == 4 && parts.all? { |p| p.match?(/\A(0|[1-9]\d{0,2})\z/) && p.to_i <= 255 }
  end
end
