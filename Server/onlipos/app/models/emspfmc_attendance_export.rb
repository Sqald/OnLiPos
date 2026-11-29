# POS で打刻した勤怠を、EMSPFMC の勤怠（POST /api/v1/ext/attendance/punches/import）へ送る。
# - 出勤・休憩の開始・休憩の終了・退勤を、それぞれ1つの打刻として送る。external_id は「onlipos-att-<勤怠ID>-<種類>」
#   で、同じものを何度送っても EMSPFMC には1回だけ入る。送れたものは attendances.emspfmc_sent に記録する
# - EMSPFMC のユーザー名（employees.emspfmc_username）がある従業員だけを送る
# - 送ったあとの修正は EMSPFMC へ反映されない（EMSPFMC の修正申請で直す）。締めた月の打刻は送らない
class EmspfmcAttendanceExport
  LOOKBACK = 45.days
  BATCH = 1000
  PATH = "/api/v1/ext/attendance/punches/import".freeze
  # 送り直しても変わらないエラー（送れたものとして扱う）
  PERMANENT_ERRORS = [ "this month is closed" ].freeze

  def self.external_id(attendance, key) = "onlipos-att-#{attendance.id}-#{key}"

  # 勤怠1件の打刻（[key, 時刻, 種類]）
  def self.punches_of(attendance)
    punches = [ [ "in", attendance.clock_in_at, "in" ] ]
    Array(attendance.breaks).each_with_index do |b, i|
      punches << [ "bs#{i}", Time.zone.parse(b["start"].to_s), "break_start" ] if b["start"]
      punches << [ "be#{i}", Time.zone.parse(b["end"].to_s), "break_end" ] if b["end"]
    end
    punches << [ "bs#{Array(attendance.breaks).size}", attendance.break_started_at, "break_start" ] if attendance.break_started_at
    punches << [ "out", attendance.clock_out_at, "out" ] if attendance.clock_out_at
    punches.select { |_, at, _| at }
  end

  def initialize(integration)
    @integration = integration
    @account = integration.user
  end

  def run
    result = { "sent" => 0, "duplicates" => 0, "failed" => 0, "errors" => [] }
    pending.each_slice(BATCH) do |rows|
      response = @integration.client.post(PATH, { source: @integration.attendance_source,
                                                  punches: rows.map { |r| r[:punch] } })
      failed = Array(response["errors"]).to_h { |e| [ e["index"], e["error"].to_s ] }
      rows.each_with_index do |row, index|
        error = failed[index]
        if error && PERMANENT_ERRORS.exclude?(error)
          result["failed"] += 1
          message = "#{row[:punch][:username]}: #{error}".truncate(120)
          result["errors"] << message if result["errors"].size < 10 && result["errors"].exclude?(message)
          next
        end
        row[:attendance].emspfmc_sent << row[:key]
      end
      result["sent"] += response["inserted"].to_i
      result["duplicates"] += response["duplicates"].to_i
      rows.map { |r| r[:attendance] }.uniq.each { |a| a.update_columns(emspfmc_sent: a.emspfmc_sent.uniq) }
    end
    result.delete("errors") if result["errors"].empty?
    result
  end

  private

  # まだ送っていない打刻（未来の時刻は送らない）
  def pending
    now = Time.current
    Attendance.joins(:employee).where(employees: { user_id: @account.id }).where.not(employees: { emspfmc_username: [ nil, "" ] })
              .where(clock_in_at: LOOKBACK.ago..).includes(:employee).order(:clock_in_at).flat_map do |attendance|
      self.class.punches_of(attendance).filter_map do |key, at, kind|
        external_id = self.class.external_id(attendance, key)
        next if attendance.emspfmc_sent.include?(external_id) || at > now

        { attendance: attendance, key: external_id,
          punch: { username: attendance.employee.emspfmc_username, at: at.iso8601, kind: kind, external_id: external_id } }
      end
    end
  end
end
