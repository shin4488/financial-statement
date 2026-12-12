require "zlib"

# アプリがSentryへ実際に送るものを、送信の直前（HTTPリクエストの本文）で集める。送信先はWebMockが受け、実際のSentryへは届かない
module SentryWire
  DSN = "https://public@sentry.invalid/1".freeze
  INITIALIZER = Rails.root.join("config/initializers/sentry.rb").to_s
  # スタックトレースに付くソースコードの行。実行時の値は入らず、検索する語がソースに書かれているだけでも一致するため、検索の対象にしない
  SOURCE_CONTEXT_KEYS = %w[pre_context context_line post_context].freeze

  # Sentryへ届いた1項目。typeは項目の種類（"event"・"transaction" など）、traceは同じ送信に付いたトレースの情報
  Item = Data.define(:type, :payload, :trace) do
    # 値かキーに needle を含む場所を、キーをたどった経路で返す
    def locations_of(needle, value = payload, path = type)
      case value
      when Hash
        value.except(*SOURCE_CONTEXT_KEYS).flat_map do |key, child|
          (key.to_s.include?(needle) ? [ "#{path}.#{key}（キー）" ] : []) + locations_of(needle, child, "#{path}.#{key}")
        end
      when Array then value.flat_map { |child| locations_of(needle, child, "#{path}[]") }
      else value.to_s.include?(needle) ? [ path ] : []
      end
    end
  end

  # ブロックの中の操作でSentryへ送信された項目を返す。
  # アプリの設定ファイルでSentryを初期化し直すため、設定ファイルが読む環境（Sentryの環境名・Railsの環境・DSN）を指定できる。
  # Sentryの環境名は、本番ではRAILS_ENVから決まる。既定ではSentryの環境名だけを本番にするため、トレースは間引かれない
  def sentry_items_sent(environment: "production", rails_env: Rails.env.to_s, dsn: DSN, &operations)
    bodies = []
    stub_request(:post, %r{\Ahttps://sentry\.invalid/}).to_return do |request|
      bodies << (request.headers["Content-Encoding"] == "gzip" ? Zlib.gunzip(request.body) : request.body)
      { status: 200, body: "{}" }
    end
    # リリース名があるときだけ送られるもの（セッション）も確かめられるよう、リリース名を与える
    with_sentry_initialized({ "SENTRY_DSN" => dsn, "SENTRY_ENVIRONMENT" => environment, "SENTRY_RELEASE" => "spec" }, rails_env, &operations)
    bodies.flat_map { |body| parse_envelope(body) }
  end

  private

  def with_sentry_initialized(env, rails_env)
    original_env = env.keys.index_with { |key| ENV[key] }
    original_rails_env = Rails.env
    ENV.update(env)
    Rails.env = rails_env
    load INITIALIZER
    # 起動時にsentry-railsが行うトレース用の購読は、送信が有効なときだけ行われる。テスト環境の起動時には行われていないため、ここで行う
    Sentry::Railtie.instance.activate_tracing
    yield
  ensure
    # プロセスの終了時と同じ処理で、送信待ちのものをすべて送り切る
    Sentry.close
    Sentry::Rails::Tracing.unsubscribe_tracing_events
    ENV.update(original_env)
    Rails.env = original_rails_env
    load INITIALIZER
  end

  def parse_envelope(body)
    envelope_header, *lines = body.split("\n")
    trace = JSON.parse(envelope_header)["trace"]
    lines.each_slice(2).map { |item_header, payload| Item.new(type: JSON.parse(item_header).fetch("type"), payload: JSON.parse(payload), trace: trace) }
  end
end
