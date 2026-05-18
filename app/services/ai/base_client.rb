# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Ai
  class BaseClient
    include Dry::Monads[:result]

    # `tools:` — array de tool definitions en formato OpenAI:
    #   [{ type: "function", function: { name: ..., description: ..., parameters: {...} } }, ...]
    # Si nil/empty, no se incluyen en el request — el modelo no sabe que existen.
    # Clientes que no soporten tools (Ollama via RubyLLM hoy) lo ignoran silently.
    def chat(messages:, model:, tools: nil)
      raise NotImplementedError, "#{self.class} must implement #chat"
    end

    # Streaming variant — yields String deltas to the block.
    # Returns Success(AiResponse) with the full accumulated content + tool_calls
    # cuando termina, o Failure(symbol) en error.
    # Tool_calls se acumulan en el AiResponse final, NO se yieldean por chunk
    # (el cliente del browser/CLI no puede dibujar tool_calls token a token).
    # Subclasses que no overrideen caen al chat no-streaming.
    def stream(messages:, model:, tools: nil, &block)
      chat(messages: messages, model: model, tools: tools)
    end

    private

    def build_response(content, model, provider, tool_calls: [], finish_reason: "stop")
      Success(AiResponse.new(
        content:       content,
        model:         model,
        provider:      provider,
        tool_calls:    tool_calls,
        finish_reason: finish_reason
      ))
    end
  end
end
