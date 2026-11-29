class GraphqlController < ApplicationController
  # query・variablesの形の誤り。送る側の誤りのため、例外として伝えず400で返す。
  # 文言はそのまま応答に載せるため、入力の値や内部の情報を含めない
  class InvalidRequest < StandardError; end

  def execute
    variables = prepare_variables(params[:variables])
    query = prepare_query(params[:query])
    operation_name = params[:operationName]
    result = FinancialStatementSchema.execute(query, variables: variables, context: {}, operation_name: operation_name)
    render json: result
  rescue InvalidRequest => e
    render json: { errors: [ { message: e.message } ] }, status: :bad_request
  rescue StandardError => e
    logger.error e.message
    logger.error e.backtrace.join("\n")
    raise e unless Rails.env.development?
    handle_error_in_development(e)
  end

  private

  # variablesはPOSTのJSONボディでもフォームデータ（JSON文字列）でも届くため、どちらもHashに揃える
  def prepare_variables(variables_param)
    case variables_param
    when String
      variables_param.present? ? parse_variables(variables_param) : {}
    when Hash
      variables_param
    when ActionController::Parameters
      variables_param.to_unsafe_hash # 変数名・型の妥当性はこの後graphql-rubyが検証する
    when nil
      {}
    else
      raise InvalidRequest, "variables must be a JSON object"
    end
  end

  # JSONとして読めても、オブジェクトでない値（配列・数値など）は変数として使えない
  def parse_variables(json)
    case variables = JSON.parse(json)
    when Hash then variables
    when nil then {}
    else raise InvalidRequest, "variables must be a JSON object"
    end
  rescue JSON::ParserError
    raise InvalidRequest, "variables must be a JSON object"
  end

  # queryがないときのエラーはgraphql-rubyが返すため、nilはそのまま渡す
  def prepare_query(query_param)
    return query_param if query_param.nil? || query_param.is_a?(String)

    raise InvalidRequest, "query must be a string"
  end

  def handle_error_in_development(e)
    render json: { errors: [ { message: e.message, backtrace: e.backtrace } ], data: {} }, status: 500
  end
end
