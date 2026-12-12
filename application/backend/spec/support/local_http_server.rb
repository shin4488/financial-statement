require "socket"

# 実際にHTTPで接続できる外部APIの代役。決まったステータスを返し、受け取ったリクエストを記録する。
# WebMockの代役はNet::HTTPの通信の手前で応答を返すため、通信を計測する処理（Sentryなど）まで含めて確かめるときに使う
class LocalHttpServer
  Request = Data.define(:method, :path, :headers, :body)

  attr_reader :requests

  def self.run(status:)
    server = new(status)
    yield server
  ensure
    server&.stop
  end

  def initialize(status)
    @status = status
    @requests = []
    @socket = TCPServer.new("127.0.0.1", 0)
    @thread = Thread.new { loop { respond(@socket.accept) } }
  end

  def url = "http://127.0.0.1:#{@socket.addr[1]}"

  def stop
    @thread.kill
    @socket.close
  end

  private

  def respond(client)
    method, path = client.gets.split
    headers = {}
    while (line = client.gets.chomp) != ""
      name, value = line.split(": ", 2)
      headers[name.downcase] = value
    end
    @requests << Request.new(method: method, path: path, headers: headers, body: client.read(headers["content-length"].to_i))
    client.write("HTTP/1.1 #{@status} Status\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
  ensure
    client&.close
  end
end
