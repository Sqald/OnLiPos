# 店舗の管理画面。店舗の登録・編集・削除に加え、店舗別価格（デフォルト価格からの上書き）の設定を扱う。
class Dashboard::StoresController < Dashboard::BaseController
  before_action :set_store, only: [ :edit, :update, :destroy, :prices, :update_prices, :import_prices, :export_prices ]

  # 自ユーザー配下の店舗一覧
  def index
    @stores = current_account.stores.order(created_at: :desc)
  end

  # 新規登録フォーム
  def new
    @store = Store.new
  end

  # 店舗を登録する
  def create
    @store = current_account.stores.build(store_params)

    if @store.save
      redirect_to dashboard_stores_path, notice: "店舗を登録しました。"
    else
      render :new, status: :unprocessable_entity
    end
  end

  # 編集フォーム
  def edit
  end

  # 店舗情報を更新する
  def update
    if @store.update(store_params)
      redirect_to dashboard_stores_path, notice: "店舗情報を更新しました。"
    else
      render :edit, status: :unprocessable_entity
    end
  end

  # 店舗を削除する
  def destroy
    if @store.destroy
      redirect_to dashboard_stores_path, notice: "店舗を削除しました。", status: :see_other
    else
      redirect_to dashboard_stores_path, status: :see_other,
                  alert: "売上・返品の履歴がある店舗は削除できません（取引記録の保存のため）。"
    end
  rescue ActiveRecord::InvalidForeignKey
    redirect_to dashboard_stores_path, status: :see_other,
                alert: "レジ・在庫などの履歴が残っているため、この店舗は削除できません。"
  end

  # 店舗別価格一覧・編集
  def prices
    load_price_page
  end

  # 店舗別価格の一括更新。送信された price_overrides を処理する。
  # 値が空またはデフォルト価格と同じ場合は store-specific 価格レコードを削除（デフォルトに戻す）。
  def update_prices
    Price.transaction do
      price_params = params[:price_overrides] || {}
      ends_params = params[:price_ends_on] || {}
      product_ids = price_params.keys.map(&:to_i)
      products_by_id = current_account.products.where(id: product_ids).index_by { |p| p.id.to_s }
      existing_prices = Price.where(store: @store, product_id: product_ids).index_by(&:product_id)

      price_params.each do |product_id_str, amount_str|
        product = products_by_id[product_id_str]
        next unless product

        price = existing_prices[product.id] || Price.new(store: @store, product: product)
        if amount_str.blank?
          price.destroy if price.persisted?
        else
          amount = amount_str.to_i
          ends_on = ends_params[product_id_str].presence&.then { |d| Date.iso8601(d) }
          if amount == product.price && ends_on.nil?
            price.destroy if price.persisted?
          else
            price.amount = amount
            price.ends_on = ends_on
            price.save!
          end
        end
      end
    end
    redirect_to prices_dashboard_store_path(@store, q: params[:q].presence, page: params[:page].presence), notice: "店舗別価格を更新しました。"
  rescue ActiveRecord::RecordInvalid, Date::Error => e
    load_price_page
    flash.now[:alert] = "更新に失敗しました: #{e.message}"
    render :prices, status: :unprocessable_entity
  end

  # 店舗価格を CSV で設定する（StorePriceImport を参照）
  def import_prices
    file = params[:file]
    return redirect_to prices_dashboard_store_path(@store), alert: "CSVファイルを選択してください。" if file.blank?
    return redirect_to prices_dashboard_store_path(@store), alert: "CSVファイルは5MB以内にしてください。" if file.size > ProductImport::MAX_SIZE

    result = StorePriceImport.new(@store).run(ProductImport.decode(file.read))
    if result.ok?
      AuditLog.record("update", details: { "操作" => "店舗価格のCSV取込", "店舗" => @store.name, "設定" => result.updated, "基本価格に戻す" => result.removed })
      redirect_to prices_dashboard_store_path(@store), notice: "店舗価格を #{result.updated} 件設定し、#{result.removed} 件を基本価格に戻しました。端末には次の同期で届きます。"
    else
      redirect_to prices_dashboard_store_path(@store), alert: "取り込めませんでした（何も変えていません）。#{result.errors.join(' / ')}"
    end
  rescue EncodingError
    redirect_to prices_dashboard_store_path(@store), alert: "CSVの文字コードを判別できません。UTF-8 または Shift_JIS で保存してください。"
  end

  # この店舗の価格を、取り込みと同じ形の CSV で出力する
  def export_prices
    # 商品名などが数式として実行されないよう、他の CSV と同じく CsvExport を通す（BOM も付く）
    csv = CsvExport.generate(%w[商品コード 商品名 基本価格 価格 期限]) do |out|
      Price.where(store: @store).includes(:product).order(:product_id).each do |p|
        out << [ p.product.code, p.product.name, p.product.price, p.amount, p.ends_on&.iso8601 ]
      end
    end
    send_data csv, filename: "store_prices_#{@store.ascii_name}_#{Date.current}.csv", type: "text/csv; charset=UTF-8"
  end

  private

  # 店舗価格の画面。商品が多いときのために、検索とページ分けをする
  def load_price_page
    products = current_account.products.where(status: :active)
    if params[:q].present?
      q = "%#{ActiveRecord::Base.sanitize_sql_like(params[:q].strip)}%"
      products = products.where("products.code ILIKE ? OR products.name ILIKE ?", q, q)
    end
    @products = products.order(:code).page(params[:page]).per(200)
    @prices_by_product_id = Price.where(store: @store, product_id: @products.map(&:id)).index_by(&:product_id)
  end

  # 自ユーザー配下の店舗をIDで取得する
  def set_store
    @store = current_account.stores.find(params[:id])
  end

  # 店舗フォームのStrong Parameters
  def store_params
    params.require(:store).permit(:ascii_name, :name, :address, :phone_number, :description)
  end
end
