# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
require "net/http"
require "json"

module Ai
  # Para providers con API OpenAI-compatible que no podemos rutear por RubyLLM
  # porque openai_api_base ya está reservado por Groq.
  #
  # #chat usa Faraday con retries automáticos (red flaky no debe traducirse
  # en fallo inmediato; la cadena de fallback ya tiene su propio fallback de
  # modelo, esto es retry del MISMO modelo en errores transientes).
  #
  # #stream sigue con Net::HTTP porque SSE requiere read_body con chunks, y
  # Faraday no soporta on_data natively cross-adapter de forma estable.
  #
  # `tools:` — array OpenAI-compatible. Si presente, el provider puede
  # responder con tool_calls en lugar (o además) de content. v3.1.
  class OpenAiCompatibleClient < BaseClient
    READ_TIMEOUT_STREAM = 120

    def chat(messages:, model:, tools: nil)
      key = api_key
      return Failure(:invalid_api_key) if key.blank?

      actual_model = strip_prefix(model)
      formatted    = format_messages(messages)

      body = { model: actual_model, messages: formatted }
      body[:tools] = tools if tools.is_a?(Array) && tools.any?

      response = connection(key).post("chat/completions") do |req|
        req.headers["Content-Type"] = "application/json"
        req.body = body.to_json
      end

      handle_response(response, model)
    rescue Faraday::Error => e
      Rails.logger.error("#{self.class} chat error: #{e.class} — #{e.message}")
      Failure(:ai_error)
    end

    def stream(messages:, model:, tools: nil, &block)
      key = api_key
      return Failure(:invalid_api_key) if key.blank?

      actual_model = strip_prefix(model)
      formatted    = format_messages(messages)
      full_content = +""
      # tool_calls vienen FRAGMENTADOS por SSE: el primer delta del index N
      # trae {id, type, function: {name}}, los siguientes traen fragmentos de
      # function.arguments que se concatenan como string. Acumulamos por index.
      tool_calls_acc = {}
      finish_reason  = "stop"

      uri = URI("#{self.class.api_base}/chat/completions")
      Net::HTTP.start(uri.host, uri.port, use_ssl: true, read_timeout: READ_TIMEOUT_STREAM) do |http|
        req = Net::HTTP::Post.new(uri)
        req["Authorization"] = "Bearer #{key}"
        req["Content-Type"]  = "application/json"

        body = { model: actual_model, messages: formatted, stream: true }
        body[:tools] = tools if tools.is_a?(Array) && tools.any?
        req.body = body.to_json

        http.request(req) do |response|
          case response.code.to_i
          when 429        then return Failure(:rate_limited)
          when 401, 403   then return Failure(:invalid_api_key)
          when 200
            finish_reason = parse_sse_stream(response, full_content, tool_calls_acc, &block)
          else
            return Failure(:ai_error)
          end
        end
      end

      build_response(
        full_content, model, provider_name,
        tool_calls:    finalize_tool_calls(tool_calls_acc),
        finish_reason: finish_reason
      )
    rescue Errno::ECONNREFUSED, SocketError, Net::OpenTimeout, Net::ReadTimeout => e
      Rails.logger.error("#{self.class} stream error: #{e.class} — #{e.message}")
      Failure(:ai_error)
    end

    private

    def connection(key)
      Http::Client.connection(
        base_url: "#{self.class.api_base}/",
        headers: { "Authorization" => "Bearer #{key}" },
        timeout: 60,
        open_timeout: 5
      )
    end

    # Devuelve el finish_reason que el provider mandó al cerrar el stream
    # ("stop" si terminó de texto, "tool_calls" si quiere ejecutar tools).
    def parse_sse_stream(response, full_content, tool_calls_acc, &block)
      buffer = +""
      finish_reason = "stop"

      response.read_body do |raw|
        buffer << raw
        while (newline = buffer.index("\n"))
          line = buffer.slice!(0, newline + 1).strip
          next unless line.start_with?("data: ")
          data = line.delete_prefix("data: ")
          next if data == "[DONE]"
          begin
            parsed   = JSON.parse(data)
            choice   = parsed.dig("choices", 0) || {}
            delta    = choice["delta"] || {}
            content  = delta["content"].to_s
            fr       = choice["finish_reason"]
            finish_reason = fr if fr

            if content.present?
              full_content << content
              block&.call(content)
            end

            accumulate_tool_call_deltas(delta["tool_calls"], tool_calls_acc) if delta["tool_calls"]
          rescue JSON::ParserError
            # fragmento malformado — ignorar y continuar
          end
        end
      end

      finish_reason
    end

    # tool_calls deltas tienen este shape OpenAI:
    #   [{ "index" => 0, "id" => "call_abc", "type" => "function",
    #      "function" => { "name" => "foo", "arguments" => "{\"a\":" } }]
    # Los chunks siguientes traen solo {"index" => 0, "function" => {"arguments" => "1}"}}
    # y hay que concatenar arguments por index. Una llamada con varias tools
    # paralelas usa index 0, 1, 2, ...
    def accumulate_tool_call_deltas(deltas, acc)
      Array(deltas).each do |d|
        idx = d["index"]
        next unless idx

        acc[idx] ||= { "id" => nil, "type" => "function", "function" => { "name" => "", "arguments" => +"" } }
        slot = acc[idx]

        slot["id"]   = d["id"]   if d["id"]
        slot["type"] = d["type"] if d["type"]

        fn = d["function"] || {}
        slot["function"]["name"]      = fn["name"] if fn["name"].present?
        slot["function"]["arguments"] << fn["arguments"].to_s if fn["arguments"]
      end
    end

    def finalize_tool_calls(acc)
      return [] if acc.empty?
      acc.keys.sort.map { |i| acc[i] }
    end

    def handle_response(response, model)
      case response.status
      when 200
        data           = JSON.parse(response.body)
        message        = data.dig("choices", 0, "message") || {}
        content        = message["content"].to_s
        tool_calls     = Array(message["tool_calls"])
        finish_reason  = data.dig("choices", 0, "finish_reason") || "stop"
        build_response(content, model, provider_name, tool_calls: tool_calls, finish_reason: finish_reason)
      when 429
        Failure(:rate_limited)
      when 401, 403
        Failure(:invalid_api_key)
      else
        Rails.logger.error("#{self.class} error #{response.status}: #{response.body.to_s.truncate(200)}")
        Failure(:ai_error)
      end
    end

    def format_messages(messages)
      messages.map do |m|
        # role "tool" usa shape distinta: {role, tool_call_id, content}.
        # role "assistant" con tool_calls usa {role, content, tool_calls}.
        # Lo demás: {role, content} clásico.
        case m[:role].to_s
        when "tool"
          { role: "tool", tool_call_id: m[:tool_call_id], content: m[:content].to_s }
        when "assistant"
          out = { role: "assistant", content: m[:content].to_s }
          out[:tool_calls] = m[:tool_calls] if m[:tool_calls].is_a?(Array) && m[:tool_calls].any?
          out
        else
          { role: m[:role], content: m[:content] }
        end
      end
    end

    def strip_prefix(model)
      model.sub(/\A#{self.class.model_prefix}\//, "")
    end
  end
end
