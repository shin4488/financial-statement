require "rails_helper"

# config/initializers/sentry.rb の設定で、アプリがSentryへ実際に送るもの
RSpec.describe "Sentryへ送る内容", type: :request do
  include SentryWire

  let(:graphql_query) { "query($limit: Int!, $offset: Int!) { financialReports(limit: $limit, offset: $offset) { stockCode } }" }

  before { host! ENV.fetch("SERVER_HOST_NAME", "www.example.com") }

  def post_graphql(path: "/graphql", variables: { limit: 1, offset: 0 }, headers: {})
    post path, params: { query: graphql_query, variables: variables }.to_json, headers: { "CONTENT_TYPE" => "application/json" }.merge(headers)
  end

  def fail_graphql
    allow(FinancialStatementSchema).to receive(:execute).and_raise(RuntimeError, "schema failed")
  end

  def with_env(values)
    original = values.keys.index_with { |key| ENV[key] }
    ENV.update(values)
    yield
  ensure
    ENV.update(original)
  end

  def of_type(items, type) = items.select { |item| item.type == type }

  def exception_types(items) = of_type(items, "event").map { |event| event.payload.dig("exception", "values", -1, "type") }

  # 送ってはいけない語が、届いた項目のどこにもないこと。あれば、その場所を失敗の内容に出す
  def expect_not_sent(items, *needles)
    found = needles.index_with { |needle| items.flat_map { |item| item.locations_of(needle) } }.reject { |_needle, locations| locations.empty? }
    expect(found).to eq({})
  end

  describe "送る条件" do
    it "本番では、リクエスト中の未処理の例外をエラーとして、そのリクエストをトランザクションとして送る" do
      fail_graphql

      items = sentry_items_sent { expect { post_graphql }.to raise_error(RuntimeError, "schema failed") }

      aggregate_failures do
        expect(items.map(&:type)).to contain_exactly("event", "transaction")
        expect(of_type(items, "event").first.payload.dig("exception", "values", -1)).to include("type" => "RuntimeError", "value" => a_string_including("schema failed"))
        expect(of_type(items, "transaction").first.payload).to include("transaction" => "GraphqlController#execute")
      end
    end

    %w[development test].each do |environment|
      it "#{environment}環境では、例外もトランザクションも送らない" do
        fail_graphql

        items = sentry_items_sent(environment: environment) do
          expect { post_graphql }.to raise_error(RuntimeError)
          Sentry.capture_message("notice")
        end

        expect(items).to be_empty
      end
    end

    it "本番でも、DSNが未設定なら送らない" do
      fail_graphql

      items = sentry_items_sent(dsn: nil) { expect { post_graphql }.to raise_error(RuntimeError) }

      expect(items).to be_empty
    end

    it "プロセスの終了（SystemExit）と停止シグナル（SignalException）は送らず、ほかの例外は送る" do
      items = sentry_items_sent do
        Sentry.capture_exception(SystemExit.new)
        Sentry.capture_exception(SignalException.new("SIGTERM"))
        Sentry.capture_exception(Interrupt.new)
        Sentry.capture_exception(ArgumentError.new("kept"))
      end

      expect(exception_types(items)).to eq [ "ArgumentError" ]
    end

    it "本番のトレースは10%に間引き、エラーは間引きに関係なく送る" do
      fail_graphql

      items = sentry_items_sent(rails_env: "production") { expect { post_graphql }.to raise_error(RuntimeError) }

      aggregate_failures do
        expect(exception_types(items)).to eq [ "RuntimeError" ]
        expect(of_type(items, "event").first.trace).to include("sample_rate" => "0.1")
      end
    end
  end

  describe "送る種類" do
    it "ログ・メトリクス・セッションは送らず、届くのはエラー・トランザクションと破棄した件数の報告だけ" do
      items = sentry_items_sent do
        # セッションはリクエストごとに集計される
        post_graphql
        Rails.logger.error("rails log")
        Sentry.logger.error("sentry log")
        Sentry.metrics.count("spec.counter")
        Sentry.capture_message("notice")
      end

      aggregate_failures do
        expect(items.map(&:type).uniq - %w[client_report]).to contain_exactly("event", "transaction")
        expect_not_sent(items, "rails log", "sentry log", "spec.counter")
      end
    end
  end

  describe "受信したリクエスト" do
    it "クエリ文字列・パラメータ・ボディ・Cookie・接続元のIPアドレスは送らず、それ以外のヘッダは送る" do
      fail_graphql

      items = sentry_items_sent do
        expect do
          post_graphql(path: "/graphql?search=query-string-value", variables: { limit: 1, offset: 0, keyword: "body-value" },
                       headers: { "Cookie" => "theme=cookie-value", "X-Forwarded-For" => "203.0.113.7", "REMOTE_ADDR" => "198.51.100.9", "User-Agent" => "spec-agent/1.0" })
        end.to raise_error(RuntimeError)
      end

      aggregate_failures do
        expect(items.map(&:type)).to contain_exactly("event", "transaction")
        expect(items.map { |item| item.payload.dig("request", "headers", "User-Agent") }).to all(eq "spec-agent/1.0")
        expect_not_sent(items, "query-string-value", "search", "body-value", "financialReports", "cookie-value", "203.0.113.7", "198.51.100.9")
      end
    end
  end

  describe "外部APIへのリクエスト" do
    # WebMockの代役はSentryによる通信の計測を通らないため、実際に接続できる代役を使う
    around do |example|
      LocalHttpServer.run(status: 403) do |api|
        @api = api
        example.run
      end
    end

    it "日次取込がEDINETへ送ったリクエストは、URLのパスまでを送り、クエリ文字列（APIキーを含む）は送らない" do
      stub_const("Edinet::Client::BASE", "#{@api.url}/api/v2")

      items = with_env("EDINET_API_KEY" => "edinet-key-value") { sentry_items_sent { DailyIngestionJob.perform_now } }

      url = "http://127.0.0.1/api/v2/documents.json"
      aggregate_failures do
        expect(@api.requests.map(&:path)).to contain_exactly(a_string_including("Subscription-Key=edinet-key-value"))
        expect(exception_types(items)).to eq [ "RuntimeError" ]
        expect(of_type(items, "event").first.payload.dig("breadcrumbs", "values")).to include(a_hash_including("category" => "net.http", "data" => a_hash_including("url" => url, "status" => 403)))
        expect(of_type(items, "transaction").first.payload["spans"]).to include(a_hash_including("op" => "http.client", "description" => "GET #{url}"))
        expect_not_sent(items, "edinet-key-value", "Subscription-Key")
      end
    end

    it "クエリ文字列とボディを付けたPOST（GA4への中継と同じ形）は、URLのパスまでを送り、クエリ文字列もボディも送らない" do
      uri = URI("#{@api.url}/mp/collect?measurement_id=G-SPEC123456&api_secret=ga-secret-value")
      stub_const("SentrySpecJob", Class.new(ApplicationJob) do
        def perform(uri)
          request = Net::HTTP::Post.new(uri)
          request.body = { events: [ { name: "relay-body-value" } ] }.to_json
          Net::HTTP.new(uri.host, uri.port).request(request)
          raise "relay failed"
        end
      end)

      items = sentry_items_sent { expect { SentrySpecJob.perform_now(uri) }.to raise_error(RuntimeError, "relay failed") }

      aggregate_failures do
        expect(@api.requests.map(&:body)).to contain_exactly(a_string_including("relay-body-value"))
        expect(of_type(items, "event").first.payload.dig("breadcrumbs", "values")).to include(a_hash_including("category" => "net.http", "data" => a_hash_including("url" => "http://127.0.0.1/mp/collect")))
        expect(of_type(items, "transaction").first.payload["spans"]).to include(a_hash_including("op" => "http.client", "description" => "POST http://127.0.0.1/mp/collect"))
        expect_not_sent(items, "ga-secret-value", "api_secret", "G-SPEC123456", "relay-body-value")
      end
    end

    it "Sentryのトレースをつなぐためのヘッダ（sentry-trace・baggage）を付けない" do
      stub_const("Edinet::Client::BASE", "#{@api.url}/api/v2")

      items = sentry_items_sent { DailyIngestionJob.perform_now }

      aggregate_failures do
        # 通信が計測されていること（計測されていなければ、ヘッダが付かないのは当然になる）
        expect(of_type(items, "transaction").first.payload["spans"]).to include(a_hash_including("op" => "http.client"))
        expect(@api.requests.size).to eq 1
        expect(@api.requests.first.headers.keys).not_to include("sentry-trace", "baggage")
      end
    end
  end

  describe "ジョブ" do
    it "失敗したジョブの引数と、例外が起きた場所のローカル変数は送らない" do
      stub_const("SentrySpecJob", Class.new(ApplicationJob) do
        def perform(argument)
          local = argument.reverse
          raise "job failed (#{local.length})"
        end
      end)

      items = sentry_items_sent { expect { SentrySpecJob.perform_now("job-argument") }.to raise_error(RuntimeError) }

      aggregate_failures do
        expect(exception_types(items)).to eq [ "RuntimeError" ]
        expect_not_sent(items, "job-argument", "job-argument".reverse)
      end
    end

    it "積んだ側のトレースを引き継がず、1件ごとに別のトレースにする" do
      stub_const("SentrySpecJob", Class.new(ApplicationJob) { def perform = nil })

      # キューのアダプタと同じく、積むときに直列化した内容から実行する
      items = sentry_items_sent { 2.times { ActiveJob::Base.execute(SentrySpecJob.new.serialize) } }

      trace_ids = of_type(items, "transaction").map { |transaction| transaction.payload.dig("contexts", "trace", "trace_id") }
      aggregate_failures do
        expect(trace_ids.size).to eq 2
        expect(trace_ids.uniq.size).to eq 2
      end
    end
  end
end
