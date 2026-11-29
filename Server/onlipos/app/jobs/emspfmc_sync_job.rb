# EMSPFMC との同期。引数なし（定期実行）なら、連携しているアカウントごとに同期を予約する。
# kind: "all"（従業員＋勤怠）/ "employees" / "attendance"。定期実行では従業員は1時間ごと、勤怠は毎回送る。
class EmspfmcSyncJob < ApplicationJob
  limits_concurrency to: 1, key: ->(integration_id = nil, *) { "emspfmc_sync:#{integration_id}" }, duration: 15.minutes

  def perform(integration_id = nil, kind = "scheduled")
    return EmspfmcIntegration.active.ids.each { |id| self.class.perform_later(id, "scheduled") } if integration_id.nil?

    integration = EmspfmcIntegration.active.find_by(id: integration_id)
    return unless integration

    Current.set(account: integration.user) do
      result = integration.last_result.to_h
      if integration.employees_enabled? && (kind.in?(%w[all employees]) || (kind == "scheduled" && integration.employee_sync_due?))
        result["employees"] = EmspfmcEmployeeSync.new(integration).run
        integration.update_columns(last_employee_sync_at: Time.current)
      end
      if integration.attendance_enabled? && kind.in?(%w[all attendance scheduled])
        result["attendance"] = EmspfmcAttendanceExport.new(integration).run
        integration.update_columns(last_attendance_sync_at: Time.current)
      end
      integration.record_success(result)
    end
  rescue EmspfmcClient::Error => e
    integration&.record_error(e.message)
  end
end
