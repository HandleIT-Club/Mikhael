# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
class CreateMessage
  include Dry::Monads[:result, :do]

  # on_chunk: Proc/lambda opcional — si se pasa, se usa streaming y se llama con cada delta (String).
  #   Nota: NO usar &block porque dry-monads Do inyecta su propio proc interno como bloque de call.
  # user_message: si ya fue guardado externamente (streaming web), se omite persist_user_message.
  # tools: array OpenAI-compatible. Si presente, el AI puede emitir tool_calls
  #   en su respuesta (v3.1 function calling nativo). Si nil/empty, comportamiento
  #   clásico (solo texto).
  # persist_assistant: si false, no persiste el assistant message (lo hace el caller,
  #   típicamente porque va a inspeccionar tool_calls antes de decidir el role/content).
  def call(conversation:, content:, system_prompt: nil, primer: nil, user_message: nil, on_chunk: nil, tools: nil, persist_assistant: true)
    yield validate(conversation.id, content)
    yield persist_user_message(conversation, content) unless user_message
    ai_response = yield dispatch(conversation, system_prompt, primer, on_chunk, tools)
    yield persist_assistant_message(conversation, ai_response) if persist_assistant

    Success(ai_response)
  end

  private

  def validate(_conversation_id, content)
    content.to_s.strip.empty? ? Failure(:invalid_input) : Success()
  end

  def persist_user_message(conversation, content)
    message = conversation.messages.create(role: "user", content: content)
    message.persisted? ? Success(message) : Failure(:persistence_error)
  end

  SKIPPABLE_FAILURES = %i[rate_limited invalid_api_key ai_error ollama_unavailable].freeze

  # on_chunk: Proc o nil. Si es Proc, se usa streaming; si es nil, request/response normal.
  # En caso de fallo durante streaming, reintenta sin streaming con el siguiente provider.
  # tools: array OpenAI-compatible o nil. Se pasa solo si el modelo actual soporta tools.
  def dispatch(conversation, system_prompt_override = nil, primer = nil, on_chunk = nil, tools = nil)
    messages         = build_messages(conversation, system_prompt_override, primer)
    current_on_chunk = on_chunk

    loop do
      client = Ai::Dispatcher.for(conversation.provider)
      # Si el modelo actual no soporta tools, no las mandamos al wire — algunos
      # providers fallan duro si reciben `tools:` con un modelo que no lo soporta.
      tools_for_model = Ai::ModelRegistry.supports_tools?(conversation.model_id) ? tools : nil

      result = if current_on_chunk
        client.stream(messages: messages, model: conversation.model_id, tools: tools_for_model, &current_on_chunk)
      else
        client.chat(messages: messages, model: conversation.model_id, tools: tools_for_model)
      end

      return result unless result.failure? && SKIPPABLE_FAILURES.include?(result.failure)

      ModelSelector.mark_rate_limited(conversation.model_id) if result.failure == :rate_limited
      next_model = ModelSelector.next_available(conversation.model_id)
      return Failure(:all_models_exhausted) unless next_model

      conversation.update!(model_id: next_model)
      current_on_chunk = nil  # fallback sin streaming — mejor respuesta completa que streaming roto
    end
  end

  def persist_assistant_message(conversation, ai_response)
    message = conversation.messages.create(
      role:     "assistant",
      content:  ai_response.content,
      model_id: ai_response.model,
      provider: ai_response.provider
    )
    message.persisted? ? Success(message) : Failure(:persistence_error)
  end

  HISTORY_LIMIT_WITH_OVERRIDE = 20

  def build_messages(conversation, system_prompt_override = nil, primer = nil)
    prompt        = system_prompt_override || system_prompt_for(conversation)
    system_prompt = { role: "system", content: prompt }
    messages      = conversation.context_messages
    messages      = messages.last(HISTORY_LIMIT_WITH_OVERRIDE) if system_prompt_override
    # v3.1: usamos to_ai_payload para que role "tool" lleve tool_call_id y
    # role "assistant" con tool_calls los exponga al modelo (multi-turn).
    chat_history  = messages.map(&:to_ai_payload)
    [ system_prompt ] + Array(primer) + chat_history
  end

  # Cuando el caller no pasa system_prompt explícito (API directa), caemos al
  # contexto unificado de la CLI surface. Mantiene reglas anti-alucinación y
  # tools disponibles — antes acá había un ModelConfig per-modelo que solo
  # exponía el preamble, sin las reglas, así que la API era más insegura que
  # web/Telegram. Ya no.
  def system_prompt_for(_conversation)
    AssistantContext.for(:cli).build
  end
end
