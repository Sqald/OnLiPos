# EMSPFMC の従業員（/api/v1/people）を OnLiPos の従業員へ取り込む。
# - 紐付けは EMSPFMC の人の ID（emspfmc_person_id）。未連携の従業員とは、ユーザー名 → 社員番号＝従業員番号 の順で照合する
# - 名前・ユーザー名・在籍状況は EMSPFMC に合わせる。休職・退職した人は利用停止（disabled_at）にし、POS で操作できなくする
#   （復職したら戻す。管理画面で止めた人は EMSPFMC の状況にかかわらず止めたままにする）
# - 新しい人の従業員番号は、EMSPFMC の社員番号（12文字以内）、なければユーザー名（12文字以内）を使う。PIN・店舗・権限は管理画面で設定する
# - 部署を指定したときは、その部署に所属する人だけを対象にする
class EmspfmcEmployeeSync
  CODE = /\A.{1,12}\z/

  def initialize(integration)
    @integration = integration
    @account = integration.user
  end

  def run
    @result = { "created" => 0, "updated" => 0, "disabled" => 0, "skipped" => 0, "errors" => [] }
    each_person do |person|
      outcome = import(person)
      @result[outcome.to_s] += 1 if outcome
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
      skip(person, e.message)
    end
    @result.delete("errors") if @result["errors"].empty?
    @result
  end

  private

  def each_person(&block)
    seen = Set.new
    filters = @integration.org_unit_ids.presence || [ nil ]
    filters.each do |org_unit_id|
      @integration.client.each_page("/api/v1/people", { limit: 200, org_unit_id: org_unit_id }) do |person|
        block.call(person) if seen.add?(person["id"])
      end
    end
  end

  def import(person)
    employee = find_employee(person)
    active = person["status"] == "active"
    if employee.nil?
      return nil unless active && @integration.create_employees

      code = new_code(person)
      return skip(person, "従業員番号に使える社員番号・ユーザー名（12文字以内で重複しないもの）がありません") unless code

      employee = @account.employees.build(code: code)
    end

    was_disabled = employee.disabled_at.present?
    employee.assign_attributes(emspfmc_person_id: person["id"], emspfmc_username: person["username"],
                               name: (person["formatted_name"].presence || person["username"]).to_s.truncate(100))
    if !active && !was_disabled
      employee.assign_attributes(disabled_at: Time.current, disabled_reason: Employee::DISABLED_BY_EMSPFMC)
    elsif active && employee.disabled_reason == Employee::DISABLED_BY_EMSPFMC
      # EMSPFMC で止めた人だけを戻す（管理画面で止めた人はそのまま）
      employee.assign_attributes(disabled_at: nil, disabled_reason: nil)
    end
    created = employee.new_record?
    return nil unless created || employee.changed?

    employee.save!
    return :created if created

    !active && !was_disabled ? :disabled : :updated
  end

  def skip(person, message)
    @result["skipped"] += 1
    @result["errors"] << "#{person['username']}: #{message}".truncate(120) if @result["errors"].size < 10
    nil
  end

  def find_employee(person)
    employees = @account.employees
    employees.find_by(emspfmc_person_id: person["id"]) ||
      employees.where(emspfmc_person_id: nil).find_by(emspfmc_username: person["username"]) ||
      (person["employee_number"].present? && employees.where(emspfmc_person_id: nil).find_by(code: person["employee_number"])) ||
      nil
  end

  def new_code(person)
    [ person["employee_number"], person["username"] ].map(&:to_s).find { |c| c.match?(CODE) && !@account.employees.exists?(code: c) }
  end
end
