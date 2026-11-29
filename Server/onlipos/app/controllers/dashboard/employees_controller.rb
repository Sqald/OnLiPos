# 従業員（POSレジ操作者）の管理画面。従業員の登録・編集・削除と、
# 店舗への紐付け・権限（PERMISSION_CATALOG）の設定を扱う。
class Dashboard::EmployeesController < Dashboard::BaseController
  before_action :set_employee, only: [ :edit, :update, :destroy ]
  before_action :set_stores, only: [ :new, :create, :edit, :update ]

  # 自ユーザー配下の従業員一覧
  def index
    @employees = current_account.employees.order(Arel.sql("disabled_at IS NOT NULL"), :code)
  end

  # 新規登録フォーム
  def new
    @employee = current_account.employees.build
  end

  # 従業員を登録し、権限（チェックボックス選択分）を同期する
  def create
    @employee = current_account.employees.build(employee_params)
    if @employee.save
      @employee.sync_permissions(permission_params)
      redirect_to dashboard_employees_path, notice: "従業員を登録しました。"
    else
      render :new, status: :unprocessable_entity
    end
  end

  # 編集フォーム（before_actionでセット済みの@employeeを表示）
  def edit
  end

  # 従業員情報を更新し、権限を同期する
  def update
    if @employee.update(employee_params)
      @employee.sync_permissions(permission_params)
      redirect_to dashboard_employees_path, notice: "従業員情報を更新しました。"
    else
      render :edit, status: :unprocessable_entity
    end
  end

  # 従業員を削除する
  def destroy
    if @employee.destroy
      redirect_to dashboard_employees_path, notice: "従業員を削除しました。"
    else
      redirect_to dashboard_employees_path,
                  alert: "売上・返品の担当履歴がある従業員は削除できません（取引記録の保存のため）。PINを外すなどで利用を停止してください。"
    end
  rescue ActiveRecord::InvalidForeignKey
    redirect_to dashboard_employees_path,
                alert: "レジ操作・在庫操作などの履歴がある従業員は削除できません（取引記録の保存のため）。"
  end

  private

  # 自ユーザー配下の従業員をIDで取得する（他ユーザーの従業員は対象外）
  def set_employee
    @employee = current_account.employees.find(params[:id])
  end

  # フォームの店舗選択肢用に自ユーザーの店舗一覧をセットする
  def set_stores
    @stores = current_account.stores
  end

  def employee_params
    p = params.require(:employee).permit(:code, :name, :pin, :pin_confirmation, :is_all_stores, :disabled, :emspfmc_username, store_ids: [])
    # EMSPFMC から取り込んだ従業員のユーザー名は EMSPFMC が原本
    p.delete(:emspfmc_username) if @employee&.linked_to_emspfmc?
    p[:emspfmc_username] = p[:emspfmc_username].presence&.strip if p.key?(:emspfmc_username)
    # 空文字の場合は nil に変換（PINなし従業員として登録）
    p[:pin] = nil if p[:pin].blank?
    p[:pin_confirmation] = nil if p[:pin_confirmation].blank?
    # 全店舗フラグがONの場合は現在のユーザーの全店舗を紐付ける。
    # それ以外は自ユーザーの店舗IDのみに絞り、他ユーザーの店舗へ紐付けられないようにする
    if p[:is_all_stores] == "1"
      p[:store_ids] = current_account.stores.ids
    elsif p.key?(:store_ids)
      p[:store_ids] = current_account.stores.where(id: p[:store_ids]).ids
    end
    p
  end

  # PERMISSION_CATALOG のキーに限定したチェックボックス値を取得する
  def permission_params
    Array(params.dig(:employee, :permission_keys)).select { |k| Employee::PERMISSION_CATALOG.key?(k) }
  end
end
