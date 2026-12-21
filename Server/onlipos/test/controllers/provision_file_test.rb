require "test_helper"

# ゼロタッチ設定ファイル（OnLiPosOS の USB メモリに置く onlipos-provision.json）の作成と、登録コードでの端末の登録
class ProvisionFileTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  BROWSER = { "User-Agent" => "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/140.0.0.0 Safari/537.36" }.freeze

  setup do
    @user = User.create!(login_name: "ztpowner", email: "ztp@example.com", password: "Password1!", password_confirmation: "Password1!",
                         first_name: "a", last_name: "b", user_type: :individual, confirmed_at: Time.current)
    @store = @user.stores.create!(name: "本店", ascii_name: "honten")
    @pos1 = @store.pos_tokens.build(name: "レジ1", ascii_name: "pos1")
    @pos1.issue_initial_password
    @pos1.save!
    @pos2 = @store.pos_tokens.create!(name: "レジ2", ascii_name: "pos2", password: "x", password_confirmation: "x")
    Rails.cache.clear
  end

  def create_file(**overrides)
    params = { store_id: @store.id, server_url: "https://pos.example.com/", os_mode: "install", wifi_source: "none",
               ip_method: "auto", ip_interface: "ethernet", expires_in_days: "7", pos_token_ids: [ @pos1.id ] }.merge(overrides)
    post dashboard_provision_files_path, params: { provision_file: params }, headers: BROWSER
  end

  def enroll(code)
    post "/api/v1/pos_devices/enroll", params: { code: code }, as: :json
  end

  test "ファイルを作ると、端末ごとの登録コード・ネットワーク・起動方法が入った JSON をダウンロードできる" do
    sign_in @user
    get new_dashboard_provision_file_path, headers: BROWSER
    assert_response :ok
    assert_select "input[name='provision_file[pos_token_ids][]']", 2

    create_file(wifi_source: "manual", wifi_ssid: "shop-wifi", wifi_password: "password123", wifi_hidden: "1",
                ip_method: "manual", ip_interface: "wifi", ip_prefix: "24", ip_gateway: "192.168.1.1", ip_dns: "192.168.1.1 8.8.8.8",
                pos_token_ids: [ @pos1.id, @pos2.id ], addresses: { @pos1.id.to_s => "192.168.1.21", @pos2.id.to_s => "192.168.1.22" })
    assert_response :ok
    assert_equal "application/json", response.media_type
    assert_match 'filename="onlipos-provision.json"', response.headers["Content-Disposition"]
    assert_equal "no-store", response.headers["Cache-Control"]

    file = JSON.parse(response.body)
    assert_equal [ "onlipos-provision", 1, "https://pos.example.com", "ztpowner" ], file.values_at("format", "version", "server", "account")
    assert_equal({ "id" => "honten", "name" => "本店" }, file["store"])
    assert_equal({ "mode" => "install" }, file["os"])
    assert_equal({ "ssid" => "shop-wifi", "hidden" => true, "security" => "psk", "password" => "password123" }, file.dig("network", "wifi"))
    assert_equal({ "interface" => "wifi", "method" => "manual", "prefix" => 24, "gateway" => "192.168.1.1", "dns" => [ "192.168.1.1", "8.8.8.8" ] },
                 file.dig("network", "ipv4"))
    assert_equal [ [ "pos1", "レジ1", "192.168.1.21" ], [ "pos2", "レジ2", "192.168.1.22" ] ],
                 file["terminals"].map { |t| t.values_at("id", "name", "address") }
    assert_in_delta 7.days.from_now.to_i, Time.iso8601(file["expires_at"]).to_i, 5

    # サーバーにはダイジェストだけ。一覧には「設定ファイル待ち」と出る
    code = file["terminals"].first["code"]
    assert_equal PosToken.digest_token(code), @pos1.reload.enrollment_code_digest
    assert @pos1.enrollment_pending?
    get dashboard_pos_devices_path, headers: BROWSER
    assert_match "設定ファイル待ち", response.body
    assert_no_match code, response.body
    assert_equal "provision_file", AuditLog.where(user: @user).order(:id).last.action
  end

  test "登録コードで端末を登録でき、コードは1回しか使えず、前のトークンと初期パスワードは使えなくなる" do
    sign_in @user
    old_token = @pos2.token
    create_file(pos_token_ids: [ @pos2.id ])
    code = JSON.parse(response.body)["terminals"].first["code"]
    sign_out @user

    enroll(code)
    assert_response :ok
    body = response.parsed_body
    assert body["success"]
    assert_equal [ @pos2.id, "ztpowner", "honten" ], body.values_at("pos_id", "user_login_name", "store_ascii_name")
    @pos2.reload
    assert_nil @pos2.enrollment_code_digest
    assert_nil @pos2.password_digest
    assert_equal "pos_enroll", AuditLog.where(user: @user).order(:id).last.action

    get "/api/v1/device_profile", headers: { "Authorization" => "Bearer #{body['token']}" }
    assert_response :ok
    get "/api/v1/device_profile", headers: { "Authorization" => "Bearer #{old_token}" }
    assert_response :unauthorized

    enroll(code)
    assert_response :unauthorized
    assert_equal "enrollment_invalid", response.parsed_body["code"]
  end

  test "期限切れ・停止中の端末は登録できず、作り直すと前のファイルは使えない" do
    code = @pos1.issue_enrollment_code!(1.day)
    travel 2.days do
      enroll(code)
      assert_response :unauthorized
      assert_equal "enrollment_expired", response.parsed_body["code"]
    end

    code = @pos1.issue_enrollment_code!(1.day)
    newer = @pos1.issue_enrollment_code!(1.day)
    enroll(code)
    assert_equal "enrollment_invalid", response.parsed_body["code"]

    @pos1.disable!("紛失")
    enroll(newer)
    assert_response :unauthorized
    assert_match "停止", response.parsed_body["message"]
  end

  test "間違ったコードを続けて送ると、しばらく受け付けない" do
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    50.times { enroll("wrong-code") }
    enroll("wrong-code")
    assert_response :too_many_requests
  ensure
    Rails.cache = original
  end

  test "入力の誤りは画面に戻して知らせ、登録コードは発行しない" do
    sign_in @user
    create_file(ip_method: "manual", addresses: { @pos1.id.to_s => "192.168.1.300" }, ip_dns: "dns.example.com")
    assert_response :unprocessable_entity
    assert_match "IPアドレス（レジ1）を IPv4 のアドレスで入力してください", response.body
    assert_match "DNS サーバーに IPv4 ではないもの", response.body
    assert_nil @pos1.reload.enrollment_code_digest

    other = @user.stores.create!(name: "支店", ascii_name: "shiten").pos_tokens.create!(name: "X", ascii_name: "posx", password: "x", password_confirmation: "x")
    create_file(pos_token_ids: [ other.id ])
    assert_response :unprocessable_entity
    create_file(server_url: "ftp://example.com")
    assert_response :unprocessable_entity
    create_file(wifi_source: "manual", wifi_ssid: "a", wifi_password: "short")
    assert_response :unprocessable_entity
  end

  test "一括設定の Wi-Fi は契約者だけが入れられ、閲覧のみのメンバーは開けない" do
    profile = @user.device_profiles.create!(name: "本店", wifi_ssid: "shop", wifi_security: :psk, wifi_password: "password1")
    sign_in @user
    create_file(wifi_source: "profile", device_profile_id: profile.id)
    assert_response :ok
    assert_equal({ "ssid" => "shop", "hidden" => false, "security" => "psk", "password" => "password1" }, JSON.parse(response.body).dig("network", "wifi"))
    sign_out @user

    manager = User.create!(owner_id: @user.id, role: :manager, login_name: "ztpmanager", email: "m@example.com", password: "Password1!", password_confirmation: "Password1!",
                           first_name: "a", last_name: "b", user_type: :individual, confirmed_at: Time.current)
    sign_in manager
    create_file(wifi_source: "profile", device_profile_id: profile.id)
    assert_response :unprocessable_entity
    assert_no_match "password1", response.body
    create_file
    assert_response :ok
    sign_out manager

    viewer = User.create!(owner_id: @user.id, role: :viewer, login_name: "ztpviewer", email: "v@example.com", password: "Password1!", password_confirmation: "Password1!",
                          first_name: "a", last_name: "b", user_type: :individual, confirmed_at: Time.current)
    sign_in viewer
    get new_dashboard_provision_file_path, headers: BROWSER
    assert_redirected_to dashboard_root_path
  end
end
