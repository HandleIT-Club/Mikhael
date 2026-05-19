# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Ai
  # Ollama y Groq comparten cliente porque RubyLLM los soporta nativamente.
  # Cerebras/SambaNova viven aparte porque el slot openai_api_base ya está
  # ocupado por Groq.
  class RubyLlmClient < BaseClient
    def initialize(llm_provider:, our_provider:, unavailable_failure: :ai_error)
      @llm_provider        = llm_provider
      @our_provider        = our_provider
      @unavailable_failure = unavailable_failure
    end

    # `tools:` se acepta por compatibilidad de signature con OpenAiCompatibleClient
    # pero se ignora silently — RubyLLM v1.15 no expone tools al modelo. Se loggea
    # `info` para que en producción veamos que el path Ollama está perdiendo tool
    # use; cuando se haga upgrade del gem (o se mueva Ollama a OpenAi-compatible),
    # se elimina el warning.
    def chat(messages:, model:, tools: nil)
      log_tools_ignored(:chat, model) if tools.is_a?(Array) && tools.any?
      build_response(build_llm_chat(messages, model).complete.content, model, @our_provider)
    rescue Errno::ECONNREFUSED => e
      log_failure(:chat, model, :unreachable, e)
      Failure(@unavailable_failure)
    rescue RubyLLM::UnauthorizedError => e
      log_failure(:chat, model, :invalid_api_key, e)
      Failure(:invalid_api_key)
    rescue RubyLLM::RateLimitError => e
      log_failure(:chat, model, :rate_limited, e)
      Failure(:rate_limited)
    rescue => e
      log_failure(:chat, model, :ai_error, e)
      Failure(:ai_error)
    end

    def stream(messages:, model:, tools: nil, &block)
      log_tools_ignored(:stream, model) if tools.is_a?(Array) && tools.any?
      response = build_llm_chat(messages, model).complete do |chunk|
        delta = chunk.content.to_s
        block.call(delta) if delta.present? && block
      end
      build_response(response.content.to_s, model, @our_provider)
    rescue Errno::ECONNREFUSED => e
      log_failure(:stream, model, :unreachable, e)
      Failure(@unavailable_failure)
    rescue RubyLLM::UnauthorizedError => e
      log_failure(:stream, model, :invalid_api_key, e)
      Failure(:invalid_api_key)
    rescue RubyLLM::RateLimitError => e
      log_failure(:stream, model, :rate_limited, e)
      Failure(:rate_limited)
    rescue => e
      log_failure(:stream, model, :ai_error, e)
      Failure(:ai_error)
    end

    private

    # Cada fallo se loggea con suficiente contexto para triagear sin tener que
    # reproducir: qué provider, qué modelo, qué método, qué categoría y el
    # mensaje crudo. Antes los rescues específicos eran silenciosos y un
    # Ollama caído pasaba desapercibido (el dispatcher hacía fallback sin
    # dejar traza). Nivel `warn` porque son recuperables (hay fallback chain).
    def log_failure(method, model, reason, error)
      Rails.logger.warn(
        "#{self.class}(#{@our_provider})##{method} model=#{model} reason=#{reason} " \
        "error=#{error.class}: #{error.message}"
      )
    end

    def log_tools_ignored(method, model)
      Rails.logger.info(
        "#{self.class}(#{@our_provider})##{method} model=#{model} tools_ignored=true " \
        "(RubyLLM no expone tools; modelo no las verá)"
      )
    end

    def build_llm_chat(messages, model)
      llm_chat = RubyLLM.chat(model: model, provider: @llm_provider, assume_model_exists: true)
      messages.each do |msg|
        if msg[:role] == "system"
          llm_chat.with_instructions(msg[:content])
        else
          llm_chat.add_message(role: msg[:role].to_sym, content: msg[:content])
        end
      end
      llm_chat
    end
  end
end
