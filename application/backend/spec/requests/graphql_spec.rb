require "rails_helper"

# 未認証で公開する /graphql が、query・variablesの形によって返す応答
RSpec.describe "GraphQLのリクエストの形", type: :request do
  let(:query) { "query($limit: Int!, $offset: Int!) { financialReports(limit: $limit, offset: $offset) { stockCode } }" }
  let(:variables) { { "limit" => 1, "offset" => 0 } }
  let(:executed) { { "data" => { "financialReports" => [] } } }

  before { host! ENV.fetch("SERVER_HOST_NAME", "www.example.com") }

  def post_json(body)
    post "/graphql", params: body.to_json, headers: { "CONTENT_TYPE" => "application/json" }
  end

  def bad_request(message)
    { "errors" => [ { "message" => message } ] }
  end

  describe "形の誤った入力は、例外にせず400とエラーの文言だけを返す" do
    {
      "JSONとして読めない文字列" => "{",
      "オブジェクトでないJSONの文字列（配列）" => "[1]",
      "オブジェクトでないJSONの文字列（数値）" => "123",
      "オブジェクトでないJSONの文字列（文字列）" => '"a"',
      "数値" => 123,
      "配列" => [ 1 ],
      "真偽値" => true
    }.each do |kind, invalid_variables|
      it "variablesが#{kind}" do
        post_json(query: query, variables: invalid_variables)

        aggregate_failures do
          expect(response).to have_http_status(:bad_request)
          expect(response.parsed_body).to eq bad_request("variables must be a JSON object")
        end
      end
    end

    it "フォームデータで届いたvariablesがJSONとして読めない文字列" do
      post "/graphql", params: { query: query, variables: "{" }

      aggregate_failures do
        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body).to eq bad_request("variables must be a JSON object")
      end
    end

    { "オブジェクト" => { "a" => 1 }, "配列" => [ "{ __typename }" ], "数値" => 123, "真偽値" => true }.each do |kind, invalid_query|
      it "queryが#{kind}" do
        post_json(query: invalid_query, variables: variables)

        aggregate_failures do
          expect(response).to have_http_status(:bad_request)
          expect(response.parsed_body).to eq bad_request("query must be a string")
        end
      end
    end
  end

  describe "正しい形の入力は、今までどおり200で返す" do
    {
      "オブジェクト" => { "limit" => 1, "offset" => 0 },
      "オブジェクトのJSONの文字列" => '{"limit":1,"offset":0}'
    }.each do |kind, valid_variables|
      it "variablesが#{kind}なら実行する" do
        post_json(query: query, variables: valid_variables)

        aggregate_failures do
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to eq executed
        end
      end
    end

    it "フォームデータで届いたvariables（JSONの文字列）でも実行する" do
      post "/graphql", params: { query: query, variables: variables.to_json }

      aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq executed
      end
    end

    { "ない" => {}, "null" => { variables: nil }, "空文字列" => { variables: "" }, "nullのJSONの文字列" => { variables: "null" } }
      .each do |kind, body|
      it "variablesが#{kind}なら、変数なしとして実行する" do
        post_json({ query: "{ financialReports(limit: 1, offset: 0) { stockCode } }" }.merge(body))

        aggregate_failures do
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to eq executed
        end
      end
    end

    it "GraphQLの検証エラー（queryがない・構文の誤り・ない項目・変数の型の誤り）は、200でerrorsを返す" do
      {
        { variables: variables } => "No query string was present",
        { query: "{" } => "Expected NAME, not end of file at [1, 1]",
        { query: "{ nope }" } => "Field 'nope' doesn't exist on type 'Query'",
        { query: query, variables: { "limit" => "a", "offset" => 0 } } => "Variable $limit of type Int! was provided invalid value"
      }.each do |body, message|
        post_json(body)

        aggregate_failures do
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body["errors"].map { |error| error["message"] }).to eq [ message ]
        end
      end
    end
  end

  it "入力の形と関係のない例外は、400にせずそのまま伝える" do
    allow(FinancialStatementSchema).to receive(:execute).and_raise(ArgumentError, "unexpected")

    expect { post_json(query: query, variables: variables) }.to raise_error(ArgumentError, "unexpected")
  end
end
