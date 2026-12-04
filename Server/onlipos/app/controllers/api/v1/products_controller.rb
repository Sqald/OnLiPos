# 商品マスタをPOS端末へ提供するAPI。
# lookup はバーコード等での単品照会、sync は差分同期によるカタログ全体の取り込みに使う。
class Api::V1::ProductsController < Api::V1::BaseController
  # GET /api/v1/products/lookup?code=... — 商品コード（JAN等）1件の照会
  def lookup
    code = params[:code].to_s.strip
    return render json: { success: false, message: "code is required" }, status: :bad_request if code.blank?

    current_store = @current_pos.store
    product = current_store.products.includes(:product_category).find_by(code: code, status: :active)

    if product.nil?
      return render json: { success: false, message: "not_found" }, status: :not_found
    end

    price = Price.find_by(store_id: current_store.id, product_id: product.id)&.amount || product.price

    render json: { success: true, product: product_json(product, price) }, status: :ok
  end

  # GET /api/v1/products/:id/image — 商品画像
  def image
    product = @current_pos.store.products.find(params[:id])
    return head :not_found unless product.image.attached?

    response.set_header("Cache-Control", "private, max-age=86400")
    send_data product.image.download, type: product.image.content_type, disposition: "inline"
  end

  # GET /api/v1/products/receipt_logo — レシートの先頭に印字するロゴ（登録が無ければ仮のロゴ）。
  # 端末は同期の settings にある receipt_logo_version が変わったときだけ取り直す
  def receipt_logo
    logo = @current_pos.store.user.logo
    response.set_header("Cache-Control", "private, max-age=86400")
    if logo.attached?
      send_data logo.download, type: logo.content_type, disposition: "inline"
    else
      send_file Rails.root.join("app/assets/images/default_receipt_logo.png"), type: "image/png", disposition: "inline"
    end
  end

  # POST /api/v1/products/sync — 商品・セット商品カタログの差分同期。
  # last_updated_at/last_id を「しおり」としたカーソルページングで、
  # 更新のあった商品を updated_at 昇順に最大1000件ずつ返す（has_more で継続要否を通知）。
  def sync
    limit = 1000

    # ストロングパラメータを使用
    last_updated_at_param = sync_params[:last_updated_at]
    last_updated_at = last_updated_at_param.present? ? (Time.zone.parse(last_updated_at_param) || Time.at(0)) : Time.at(0)
    last_id = (sync_params[:last_id] || 0).to_i

    # 適用日を迎えた価格・税率の変更を反映してから配布する
    ScheduledProductChange.apply_due!(@current_pos.store.user)

    # サーバーの「現在時刻」を取得（同期開始時にFlutterに教えるため）
    server_time = Time.current

    # 現在のPOS端末が所属する店舗を取得
    current_store = @current_pos.store

    # 「しおり」以降のデータを1000件取得する（updated_at順、同じ時刻ならid順）
    products = current_store.products
                            .includes(:product_category, :image_attachment, option_groups: :option_items)
                            .where("(products.updated_at > ?) OR (products.updated_at = ? AND products.id > ?)", last_updated_at, last_updated_at, last_id)
                            .order(updated_at: :asc, id: :asc)
                            .limit(limit)

    # 取得した商品IDに対応する、この店舗の価格情報を取得
    product_ids = products.map(&:id)
    prices = Price.where(store_id: current_store.id, product_id: product_ids).index_by(&:product_id)

    # 1000件ピッタリ取れたら「まだ続きがある」と判定
    has_more = products.length == limit

    # 今回取得した最後のレコード情報を取得（次回リクエスト用）
    last_record = products.last
    next_updated_at = last_record ? last_record.updated_at : last_updated_at
    next_id = last_record ? last_record.id : last_id

    # レスポンス用データの作成
    response_products = products.map do |product|
      # 店舗ごとの価格設定があればそれを優先し、なければ基本価格を使用
      current_price = prices[product.id]&.amount || product.price

      product_json(product, current_price)
    end

    # セット商品の同期（全件、カーソルなし）
    bundles = current_store.user.product_bundles
                           .includes(product_bundle_items: :product)
                           .where(status: :active)
    response_bundles = bundles.map do |bundle|
      {
        id: bundle.id,
        code: bundle.code,
        name: bundle.name,
        price: bundle.price,
        items: bundle.product_bundle_items.map do |item|
          {
            product_id: item.product_id,
            product_code: item.product&.code,
            quantity: item.quantity
          }
        end
      }
    end

    render json: {
      success: true,
      server_time: server_time, # 同期開始時の基準となる時刻
      has_more: has_more,
      last_updated_at: next_updated_at,
      last_id: next_id,
      products: response_products,
      bundles: response_bundles,
      categories: categories_json,
      promotions: promotions_json,
      scheduled_changes: scheduled_changes_json,
      settings: settings_json
    }, status: :ok
  end

  private

  def product_json(product, price)
    {
      id: product.id,
      code: product.code,
      name: product.name,
      description: product.description,
      status: product.status,
      price: price,
      list_price: product.price,
      tax_rate: product.tax_rate,
      tax_type: Product.tax_types[product.tax_type],
      eat_in_tax_rate: product.eat_in_tax_rate,
      eat_in_price: product.eat_in_price,
      min_age: product.min_age,
      sold_by_weight: product.sold_by_weight,
      variant_group: product.variant_group,
      variant_name: product.variant_name,
      image_version: product.image_attachment&.blob_id,
      updated_at: product.updated_at,
      category_id: product.product_category_id,
      category_name: product.product_category&.name,
      option_groups: product.option_groups.map { |g|
        { id: g.id, name: g.name, min_select: g.min_select, max_select: g.max_select,
          items: g.option_items.map { |i| { id: i.id, name: i.name, price: i.price } } }
      }
    }
  end

  def promotions_json
    @current_pos.store.user.promotions.where(active: true).includes(:products).order(:id).map do |p|
      { id: p.id, name: p.name, kind: p.kind, category_id: p.product_category_id, product_ids: p.product_ids, percent_off: p.percent_off,
        fixed_price: p.fixed_price, set_quantity: p.set_quantity, starts_on: p.starts_on, ends_on: p.ends_on,
        start_minute: p.start_minute, end_minute: p.end_minute, weekdays: p.weekdays }
    end
  end

  # 端末がオフラインでも適用日から新しい価格・税率で会計できるよう、予約中の変更を配布する
  def scheduled_changes_json
    store = @current_pos.store
    store.user.scheduled_product_changes.pending.where(store_id: [ nil, store.id ]).where(effective_on: ..90.days.from_now.to_date)
         .order(:effective_on, :id).map do |c|
      { product_id: c.product_id, store_price: c.store_id.present?, effective_on: c.effective_on, price: c.price, tax_rate: c.tax_rate,
        tax_type: c.tax_type && ScheduledProductChange.tax_types[c.tax_type], eat_in_price: c.eat_in_price, eat_in_tax_rate: c.eat_in_tax_rate }
    end
  end

  # 会計に必要な契約の設定
  # カテゴリの階層（全件。数は多くないのでしおりなしで毎回送る）
  def categories_json
    @current_pos.store.user.product_categories.order(:display_order, :name).map do |c|
      { id: c.id, name: c.name, parent_id: c.parent_id, display_order: c.display_order }
    end
  end

  def settings_json
    account = @current_pos.store.user
    {
      invoice_registration_number: account.invoice_registration_number,
      tax_rounding_method: account.tax_rounding_method,
      point_yen_per_point: account.point_yen_per_point,
      receipt_footer: account.receipt_footer,
      digital_receipt_enabled: account.digital_receipt_enabled,
      receipt_logo_enabled: account.receipt_logo_enabled,
      receipt_logo_version: account.logo_version,
      instore_barcode: {
        enabled: account.instore_barcode_enabled,
        prefixes: InstoreBarcode.prefixes(account.instore_barcode_prefixes),
        item_digits: account.instore_barcode_item_digits,
        price_tax_included: account.instore_price_tax_included
      }
    }
  end

  # sync アクション用のストロングパラメータ（ページングの「しおり」）
  def sync_params
    params.permit(:last_updated_at, :last_id)
  end
end
