require "test_helper"

# EMSPFMC（企業総合管理システム）との連携: 従業員の取り込み・勤怠の送信・管理画面
class EmspfmcIntegrationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  # EMSPFMC の API の代わり
  class FakeEmspfmc
    attr_accessor :people, :imported, :requests, :import_errors, :status

    def initialize
      @people = []
      @imported = {}
      @requests = []
      @import_errors = {}
      @status = nil
    end

    def call(method, uri, body)
      @requests << [ method, uri.to_s, body ]
      return [ @status, { "detail" => "denied" } ] if @status

      case [ method, uri.path ]
      when [ :get, "/api/v1/people" ]
        params = URI.decode_www_form(uri.query.to_s).to_h
        rows = params["org_unit_id"] ? @people.select { |p| p["org_units"].to_a.include?(params["org_unit_id"]) } : @people
        offset = params["cursor"].to_i
        page = rows[offset, 2] || []
        [ 200, { "items" => page, "next_cursor" => (offset + 2 < rows.size ? (offset + 2).to_s : nil) } ]
      when [ :post, "/api/v1/ext/attendance/punches/import" ]
        return [ 422, { "detail" => "punches: too short" } ] if body[:punches].empty?

        inserted = duplicates = 0
        errors = []
        body[:punches].each_with_index do |p, i|
          if (error = @import_errors[p[:username]])
            errors << { "index" => i, "error" => error }
          elsif @imported.key?(p[:external_id])
            duplicates += 1
          else
            @imported[p[:external_id]] = p
            inserted += 1
          end
        end
        [ 200, { "source" => body[:source], "inserted" => inserted, "duplicates" => duplicates, "errors" => errors } ]
      else
        [ 404, { "detail" => "not found" } ]
      end
    end
  end

  def person(id, username, name, number: nil, status: "active", org_units: [])
    { "id" => id, "username" => username, "formatted_name" => name, "employee_number" => number, "status" => status, "org_units" => org_units }
  end

  setup do
    @user = User.create!(login_name: "emsowner", email: "ems@example.com", password: "Password1!", password_confirmation: "Password1!",
                         first_name: "a", last_name: "b", user_type: :individual, confirmed_at: Time.current)
    @store = @user.stores.create!(name: "S1", ascii_name: "storeone")
    @pos = @store.pos_tokens.create!(name: "P1", ascii_name: "pos1", password: "x", password_confirmation: "x")
    @auth = { "Authorization" => "Bearer #{@pos.token}" }
    @fake = FakeEmspfmc.new
    EmspfmcClient.transport = @fake
    @integration = EmspfmcIntegration.create!(user: @user, enabled: true, base_url: "https://portal.example.com", api_key: "emk_test")
  end

  teardown { EmspfmcClient.transport = nil }

  test "API キーは暗号化して保存し、https 以外の URL は受け付けない" do
    assert_equal "emk_test", @integration.reload.api_key
    assert_not_includes @integration.api_key_ciphertext, "emk_test"
    @integration.base_url = "http://portal.example.com"
    assert_not @integration.valid?
    @integration.base_url = "https://portal.example.com"
    @integration.org_unit_ids_text = "not-a-uuid"
    assert_not @integration.valid?
  end

  test "相手が同じ next_cursor を返し続けても、一覧の読み込みは止まる" do
    EmspfmcClient.transport = ->(_method, _uri, _body) { [ 200, { "items" => [], "next_cursor" => "same" } ] }
    error = assert_raises(EmspfmcClient::Error) { @integration.client.each_page("/api/v1/people") { } }
    assert_match "繰り返し", error.message
  end

  test "従業員を取り込み、名前・在籍状況を合わせる（管理画面で止めた人は止めたまま）" do
    existing = @user.employees.create!(code: "1001", name: "旧姓 花子", pin: "1234")
    manual = @user.employees.create!(code: "1003", name: "停止", disabled: "1")
    @fake.people = [
      person("p1", "hanako", "山田 花子", number: "1001"),
      person("p2", "taro", "佐藤 太郎", number: "1002"),
      person("p3", "jiro", "鈴木 次郎", number: "1003"),
      person("p4", "gone", "退職 者", number: "1004", status: "terminated"),
      person("p5", "a-very-long-username", "長い 名前", number: "1234567890123")
    ]
    result = EmspfmcEmployeeSync.new(@integration).run

    assert_equal [ 1, 2, 0, 1 ], result.values_at("created", "updated", "disabled", "skipped")
    assert_equal [ "山田 花子", "hanako", "p1" ], existing.reload.values_at(:name, :emspfmc_username, :emspfmc_person_id)
    assert existing.authenticate_pin("1234"), "PIN はそのまま"
    taro = @user.employees.find_by!(emspfmc_person_id: "p2")
    assert_equal [ "1002", "佐藤 太郎" ], [ taro.code, taro.name ]
    assert_not @user.employees.exists?(emspfmc_person_id: "p4"), "退職した人は追加しない"
    assert manual.reload.disabled?

    # 休職 → 停止、復職 → 戻る。管理画面で止めた人は戻さない
    @fake.people[0]["status"] = "suspended"
    assert_equal 1, EmspfmcEmployeeSync.new(@integration).run["disabled"]
    assert existing.reload.disabled?
    assert_not existing.can_access_store?(@store)
    @fake.people[0]["status"] = "active"
    EmspfmcEmployeeSync.new(@integration).run
    assert_not existing.reload.disabled?
    assert manual.reload.disabled?
  end

  test "部署を指定すると、その部署の人だけを取り込み、未登録の人を追加しない設定もできる" do
    unit = "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b"
    @fake.people = [ person("p1", "a", "A", number: "1", org_units: [ unit ]), person("p2", "b", "B", number: "2") ]
    @integration.update!(org_unit_ids_text: unit.upcase)
    EmspfmcEmployeeSync.new(@integration).run
    assert_equal [ "1" ], @user.employees.pluck(:code)

    @integration.update!(org_unit_ids: [], create_employees: false)
    EmspfmcEmployeeSync.new(@integration).run
    assert_equal [ "1" ], @user.employees.pluck(:code)
  end

  test "停止中の従業員はレジで PIN 認証できない" do
    employee = @user.employees.create!(code: "E1", name: "E1", pin: "1234", is_all_stores: true)
    post "/api/v1/attendances", params: { code: "E1", pin: "1234", punch: "clock_in" }, headers: @auth, as: :json
    assert_response :created
    employee.update!(disabled: "1")
    post "/api/v1/attendances", params: { code: "E1", pin: "1234", punch: "clock_out" }, headers: @auth, as: :json
    assert_response :unauthorized
  end

  test "打刻を EMSPFMC の勤怠へ送り、同じものは二度送らない" do
    employee = @user.employees.create!(code: "E1", name: "E1", pin: "1234", is_all_stores: true, emspfmc_username: "taro")
    @user.employees.create!(code: "E2", name: "未連携", pin: "1234", is_all_stores: true)
    travel_to Time.zone.local(2026, 12, 1, 9, 0)
    assert_enqueued_with(job: EmspfmcSyncJob, args: [ @integration.id, "attendance" ]) do
      post "/api/v1/attendances", params: { code: "E1", pin: "1234", punch: "clock_in" }, headers: @auth, as: :json
    end
    post "/api/v1/attendances", params: { code: "E2", pin: "1234", punch: "clock_in" }, headers: @auth, as: :json
    travel 3.hours
    post "/api/v1/attendances", params: { code: "E1", pin: "1234", punch: "break_start" }, headers: @auth, as: :json

    result = EmspfmcAttendanceExport.new(@integration).run
    assert_equal 2, result["sent"]
    assert_equal %w[in break_start], @fake.imported.values.map { |p| p[:kind] }

    travel 1.hour
    post "/api/v1/attendances", params: { code: "E1", pin: "1234", punch: "clock_out" }, headers: @auth, as: :json
    EmspfmcAttendanceExport.new(@integration).run
    attendance = employee.attendances.last
    assert_equal %w[in bs0 be0 out].map { |k| "onlipos-att-#{attendance.id}-#{k}" }, @fake.imported.keys
    assert_equal [ "2026-12-01T12:00:00+09:00", "2026-12-01T13:00:00+09:00" ], attendance.breaks.first.values_at("start", "end").map { |t| Time.zone.parse(t).iso8601 }
    assert_equal [ "taro" ], @fake.imported.values.map { |p| p[:username] }.uniq
    assert_equal "onlipos", @fake.requests.last[2][:source]

    @fake.requests.clear
    assert_equal 0, EmspfmcAttendanceExport.new(@integration).run["sent"]
    assert_empty @fake.requests, "送るものがなければ通信しない"
  end

  test "送れなかった打刻は次回に送り直し、締めた月の打刻は送り直さない" do
    employee = @user.employees.create!(code: "E1", name: "E1", emspfmc_username: "taro")
    other = @user.employees.create!(code: "E2", name: "E2", emspfmc_username: "closed")
    Attendance.create!(employee: employee, store: @store, clock_in_at: 2.hours.ago)
    Attendance.create!(employee: other, store: @store, clock_in_at: 2.hours.ago)
    @fake.import_errors = { "taro" => "person not found: taro", "closed" => "this month is closed" }

    result = EmspfmcAttendanceExport.new(@integration).run
    assert_equal [ 0, 1, [ "taro: person not found: taro" ] ], result.values_at("sent", "failed", "errors")
    @fake.import_errors = {}
    assert_equal 1, EmspfmcAttendanceExport.new(@integration).run["sent"]
    assert_equal [ "taro" ], @fake.imported.values.map { |p| p[:username] }
  end

  test "同期ジョブは結果とエラーを記録し、連携を止めると何もしない" do
    @fake.people = [ person("p1", "hanako", "山田 花子", number: "1001") ]
    EmspfmcSyncJob.perform_now(@integration.id, "all")
    @integration.reload
    assert_equal 1, @integration.last_result.dig("employees", "created")
    assert @integration.last_employee_sync_at
    assert_nil @integration.last_error

    @fake.status = 401
    EmspfmcSyncJob.perform_now(@integration.id, "all")
    assert_match "401", @integration.reload.last_error

    @integration.update!(enabled: false)
    @fake.requests.clear
    assert_no_enqueued_jobs(only: EmspfmcSyncJob) { EmspfmcSyncJob.perform_now }
    EmspfmcSyncJob.perform_now(@integration.id, "all")
    assert_empty @fake.requests
  end

  test "管理画面で連携を設定・確認できる（契約者のみ）" do
    sign_in @user
    get dashboard_emspfmc_integration_path
    assert_response :ok
    patch dashboard_emspfmc_integration_path, params: { emspfmc_integration: { enabled: "0" } }
    assert_redirected_to new_dashboard_reauthentication_path
    post dashboard_reauthentication_path, params: { password: "Password1!" }

    patch dashboard_emspfmc_integration_path, params: { emspfmc_integration: { enabled: "1", base_url: "https://ems.example.com", api_key: "",
                                                                               sync_employees: "1", sync_attendance: "0", attendance_source: "shop" } }
    assert_redirected_to dashboard_emspfmc_integration_path
    @integration.reload
    assert_equal [ "https://ems.example.com", "emk_test", false, "shop" ], [ @integration.base_url, @integration.api_key, @integration.sync_attendance, @integration.attendance_source ]
    assert_enqueued_jobs 1, only: EmspfmcSyncJob

    post check_dashboard_emspfmc_integration_path
    assert_response :ok
    assert_select "td", text: /使えます/, count: 2

    member = User.create!(owner_id: @user.id, role: :manager, login_name: "emsmanager", email: "m@example.com", password: "Password1!", password_confirmation: "Password1!",
                          first_name: "a", last_name: "b", user_type: :individual, confirmed_at: Time.current)
    sign_in member
    get dashboard_emspfmc_integration_path
    assert_redirected_to dashboard_root_path
  end
end
