Sentry.init do |config|
  config.dsn = ENV["SENTRY_DSN"]

  # 本番のみ送信する: development/testはローカル作業のエラー（DB未起動・デバッグ片等）がそのまま流れてノイズになるため
  config.enabled_environments = %w[production]
  # 運用スクリプトの正常終了（exit）や停止シグナル（kill・デプロイ再起動）は障害ではないため送信しない。予期しないOOM等のSIGTERMも見えなくなるトレードオフは許容する
  config.excluded_exceptions += %w[SystemExit SignalException]

  # 送るのはエラーとトレースだけにする。ログとメトリクスは、SDKや連携するgemが自動で出すものも含めて送信の前に捨てる
  config.before_send_log = ->(_log) { nil }
  config.before_send_metric = ->(_metric) { nil }
  # リクエスト数の集計（セッション）は使っていないため送らない
  config.auto_session_tracking = false

  # 本番は間引く: /graphqlは未認証で誰でも叩けるため、全リクエストをトレースすると大量リクエストでSentryのクォータを消費する。エラー通知はこの値に影響されない
  config.traces_sample_rate = Rails.env.production? ? 0.1 : 1.0
  # 外部API（EDINET・GA4）へのリクエストには、トレースをつなぐためのヘッダを付けない: つなぐ先が自分のサービスではなく、ヘッダにはDSNの公開キーが含まれるため
  config.trace_propagation_targets = []
  # ジョブは、積んだ側のトレースを引き継がず1件ごとに別のトレースにする: 日次ジョブは常駐するスレッドが積むため、引き継ぐとすべての実行が同じトレースになり、間引きの判定もプロセスの起動ごとに1回だけになる
  config.rails.active_job_propagate_traces = false

  config.breadcrumbs_logger = [ :active_support_logger, :http_logger ]

  # イベントに載せるデータは、SDKの既定値に任せず項目ごとに決める: 外部APIのURLにはEDINETのSubscription-Keyが含まれ、既定値はSDKの更新で変わるため
  collection = config.data_collection
  # 利用者を特定する情報（接続元のIPアドレス・Cookie）は送らない
  collection.user_info = false
  collection.cookies = false
  # リクエストヘッダは調査に使うため送る。接続元や利用者を表すヘッダは値を伏せる
  collection.http_headers.request.mode = :deny_list
  collection.http_headers.request.terms = %w[forwarded -ip _ip remote via _user -user]
  collection.http_headers.response = false
  # リクエストの内容（受信・送信のボディ、クエリ文字列、受信したパラメータ）は送らない
  collection.http_bodies = []
  collection.url_query_params = false
  collection.graphql.document = false
  collection.graphql.variables = false
  # SQL・Redisコマンドに渡した値、ジョブの引数、例外が起きた場所のローカル変数は送らない
  collection.database_query_data = false
  collection.queues = false
  collection.stack_frame_variables = false
end
