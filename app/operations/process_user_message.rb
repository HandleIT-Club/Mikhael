# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Orquesta TODO el flujo de un mensaje entrante en una conversation:
#
#   1. Valida contenido (no vacío).
#   2. Persiste el mensaje del user + lo empuja a la UI.
#   3. Intenta un slash command (/dispositivos, /zona...). Si match, responde y termina.
#   4. Intenta intent router (qué hora es, cómo están los devices...). Si match, responde.
#   5. Intenta preempt de reminder (Tools::Preempt). Si match, crea reminder sin AI.
#   6. Llama al AI. Hay dos paths:
#      a. Modelo SOPORTA tools (Groq/Cerebras/SambaNova): multi-turn loop con
#         function calling nativo. El AI emite tool_calls → Tools::Executor
#         los ejecuta → resultados van como messages role:"tool" al próximo
#         turno → loop hasta que el AI responde sin tool_calls (reply final)
#         o hasta MAX_TOOL_TURNS=3.
#      b. Modelo NO SOPORTA tools (Ollama hoy): single-turn legacy. AI emite
#         JSON crudo en content → ToolCallExecutor lo parsea y ejecuta.
#   7. Broadcastea cambios (título, modelo, memory generation).
#
# Devuelve un Result. El reply concreto ya fue empujado vía broadcaster.
class ProcessUserMessage
  include Dry::Monads[:result]

  # Marcadores para que el caller sepa qué pasó (logging, métricas, etc).
  Outcome = Data.define(:kind, :assistant_message)

  TITLE_TRIGGER_COUNT = 2  # generamos título al segundo turno

  # Límite de turnos del loop de tool calling. Si el AI no llega a un reply
  # final en 3 vueltas, paramos para evitar runaway. Es el patrón estándar
  # OpenAI ReAct: 1-2 vueltas cubren el 95% de los casos, 3 deja margen.
  MAX_TOOL_TURNS = 3

  # `surface` controla:
  #   - El AssistantContext que se inyecta (concision_rule por surface).
  #   - El surface que recibe handlers (afecta el formato del reply).
  def initialize(conversation:, user:, broadcaster: NullChatBroadcaster.new, surface: :web)
    @conversation = conversation
    @user         = user
    @broadcaster  = broadcaster
    @surface      = surface
  end

  def call(content)
    content = content.to_s
    return Failure(:invalid_input) if content.strip.empty?

    Rails.logger.tagged("user=#{@user&.id || '-'}", "conv=#{@conversation.id}") do
      relevant_memories = first_message? ? Memory.relevant_for(user: @user, message: content).to_a : []

      user_message = persist_user_message(content)
      @broadcaster.append_message(user_message)

      if (cmd = CommandRouter.handle(content, user: @user, conversation: @conversation))
        Rails.logger.info("ProcessUserMessage: command match — content=#{content.truncate(40).inspect}")
        return Success(reply_with_text(cmd.reply))
      end

      if (intent = MessageIntentRouter.intercept(content))
        Rails.logger.info("ProcessUserMessage: intent match — content=#{content.truncate(40).inspect}")
        return Success(reply_with_text(intent.reply, persist: intent.assistant_persist))
      end

      # Reminder intent: detección temprana ANTES del AI. Tools::Preempt es
      # la migración limpia del antiguo ToolCallExecutor#preempt_from_intent.
      preempt = Tools::Preempt.from_intent(content, user: @user, surface: @surface)
      if preempt
        Rails.logger.info("ProcessUserMessage: preempt (reminder intent) — content=#{content.truncate(40).inspect}")
        return Success(reply_with_text(preempt.reply, persist: preempt.assistant_persist, kind: :preempt))
      end

      Rails.logger.info("ProcessUserMessage: AI turn — model=#{@conversation.model_id} provider=#{@conversation.provider}")
      run_ai_turn(content, user_message, relevant_memories)
    end
  end

  private

  def persist_user_message(content)
    @conversation.messages.create!(role: "user", content: content)
  end

  # Para slash commands, intent router y preempt. Persiste un assistant
  # message y lo muestra inmediato. No pasa por el AI ni streaming.
  #
  # Antes acá usábamos `persist || reply_text` con la idea de que el AI
  # viera un summary corto en el contexto futuro en vez del bloque
  # formateado. Pero la consecuencia era que el USER veía esa versión
  # interna ("El usuario consultó por sus dispositivos. Hay 1: ...") en
  # lugar del reply bonito ("📡 *Estado de dispositivos:*..."). Mal
  # tradeoff. Ahora persistimos siempre el reply formateado — el AI
  # entiende markdown y los tokens extra son irrelevantes a esta escala.
  #
  # `kind:` permite distinguir el origen en el Outcome (:deterministic vs
  # :preempt) — útil para tests y métricas.
  # `persist:` queda como parámetro ignorado por compat con callers viejos.
  def reply_with_text(reply_text, persist: nil, kind: :deterministic)
    _ = persist  # vestigial, ver doc arriba
    assistant_msg = @conversation.messages.create!(role: "assistant", content: reply_text)
    @broadcaster.append_message(assistant_msg)
    maybe_update_title
    Outcome.new(kind: kind, assistant_message: assistant_msg)
  end

  def run_ai_turn(content, user_message, relevant_memories = [])
    @broadcaster.show_streaming_placeholder
    original_model = @conversation.model_id

    context       = AssistantContext.for(@surface)
    primer        = context.primer

    # Decisión clave: ¿este modelo soporta function calling nativo?
    # Si sí: loop multi-turn con tools schema en el request body. El system
    # prompt NO describe los tools (van por `tools:`).
    # Si no: single-turn legacy con ToolCallExecutor parseando JSON crudo.
    # El system prompt SÍ describe los tools (modelo necesita esa guía).
    if Ai::ModelRegistry.supports_tools?(@conversation.model_id)
      system_prompt = context.build(memories: relevant_memories)
      run_tool_loop(content, user_message, system_prompt, primer, original_model)
    else
      system_prompt = context.build(memories: relevant_memories, legacy_tools: true)
      run_legacy_ai_turn(content, user_message, system_prompt, primer, original_model)
    end
  end

  # v3.1 — Multi-turn loop con function calling nativo OpenAI-compatible.
  #
  # Cada vuelta:
  #   1. Llamar a CreateMessage con tools schema y streaming.
  #   2. Si AI emite tool_calls → persistir assistant intermedio + ejecutar
  #      cada tool → persistir un message role:"tool" por cada observation →
  #      próxima vuelta (el AI ve los results en el contexto).
  #   3. Si AI responde SIN tool_calls → ese es el reply final. Persistir,
  #      broadcastear, salir.
  #
  # Si llegamos a MAX_TOOL_TURNS sin reply, paramos con un warning humano.
  def run_tool_loop(user_content, user_message, system_prompt, primer, original_model)
    tools_schema = Tools::Registry.openai_schema_for(user: @user, surface: @surface)
    buffer       = +""

    MAX_TOOL_TURNS.times do |turn_index|
      buffer.clear

      result = CreateMessage.new.call(
        conversation:      @conversation,
        content:           user_content,
        user_message:      user_message,
        system_prompt:     system_prompt,
        primer:            primer,
        tools:             tools_schema,
        persist_assistant: false,  # nosotros persistimos abajo con el shape correcto (tool_calls)
        on_chunk:          ->(chunk) { buffer << chunk; @broadcaster.stream_chunk(buffer) }
      )

      if result.failure?
        @broadcaster.remove_streaming_placeholder
        return Failure(:ai_error)
      end

      ai_response = result.value!
      @conversation.reload

      if ai_response.has_tool_calls?
        # Persistir el assistant intermedio con tool_calls + content (puede
        # estar vacío). displayable_messages lo va a ocultar si content="".
        @conversation.messages.create!(
          role:       "assistant",
          content:    ai_response.content.to_s,
          model_id:   ai_response.model,
          provider:   ai_response.provider,
          tool_calls: ai_response.tool_calls.to_json
        )

        # Ejecutar cada tool_call y persistir su observation.
        ai_response.tool_calls.each do |tc|
          observation = Tools::Executor.call(tc, user: @user, surface: @surface, conversation: @conversation)
          @conversation.messages.create!(
            role:         "tool",
            tool_call_id: tc["id"],
            content:      observation.to_json
          )
        end

        # ¿Llegamos al máximo de vueltas sin reply final?
        if turn_index + 1 >= MAX_TOOL_TURNS
          return finalize_max_turns(original_model)
        end

        # Otra vuelta: el AI verá los tool results en context_messages.
        next
      end

      # Reply final (sin tool_calls): persistir el assistant message visible
      # y cerrar.
      return finalize_final_reply(ai_response, original_model)
    end

    # Inalcanzable: el loop siempre retorna desde adentro.
    Failure(:ai_error)
  end

  # Legacy path para modelos que no soportan tools nativos (Ollama hoy).
  # Mismo flujo que pre-v3.1: single-turn, ToolCallExecutor parsea JSON crudo
  # del content.
  def run_legacy_ai_turn(content, user_message, system_prompt, primer, original_model)
    buffer = +""

    result = CreateMessage.new.call(
      conversation:  @conversation,
      content:       content,
      user_message:  user_message,
      system_prompt: system_prompt,
      primer:        primer,
      on_chunk:      ->(chunk) { buffer << chunk; @broadcaster.stream_chunk(buffer) }
    )

    @conversation.reload

    result.either(
      ->(ai_response) { finalize_legacy_ai_turn(ai_response, content, original_model) },
      ->(_error)      { @broadcaster.remove_streaming_placeholder; Failure(:ai_error) }
    )
  end

  # Para el legacy path: ToolCallExecutor parsea el JSON del content del AI
  # y sobreescribe el assistant message con la confirmación humana.
  def finalize_legacy_ai_turn(ai_response, user_content, original_model)
    assistant_msg = @conversation.messages.where(role: "assistant").last
    tool_result   = ToolCallExecutor.new(user_message: user_content, user: @user, surface: @surface).call(ai_response.content)

    if tool_result&.silenced?
      assistant_msg&.destroy
      @broadcaster.remove_streaming_placeholder
      return Success(Outcome.new(kind: :dedup, assistant_message: nil))
    end

    assistant_msg.update!(content: tool_result.assistant_persist) if tool_result&.reply.present?
    @broadcaster.replace_streaming_placeholder(assistant_msg)

    maybe_update_title
    @broadcaster.update_model_selector if @conversation.model_id != original_model
    maybe_generate_memory

    Success(Outcome.new(kind: :ai, assistant_message: assistant_msg))
  end

  # Reply final del loop multi-turn: persistir como assistant visible.
  def finalize_final_reply(ai_response, original_model)
    final_msg = @conversation.messages.create!(
      role:     "assistant",
      content:  ai_response.content.presence || "(sin respuesta)",
      model_id: ai_response.model,
      provider: ai_response.provider
    )

    @broadcaster.replace_streaming_placeholder(final_msg)
    maybe_update_title
    @broadcaster.update_model_selector if @conversation.model_id != original_model
    maybe_generate_memory

    Success(Outcome.new(kind: :ai, assistant_message: final_msg))
  end

  # MAX_TOOL_TURNS exhausted sin reply final: avisamos al user que paramos.
  def finalize_max_turns(original_model)
    warning = "⚠️ Tuve que parar tras #{MAX_TOOL_TURNS} vueltas de herramientas. Probá con una acción más simple o más específica."
    msg = @conversation.messages.create!(role: "assistant", content: warning)
    @broadcaster.replace_streaming_placeholder(msg)
    maybe_update_title
    @broadcaster.update_model_selector if @conversation.model_id != original_model
    Success(Outcome.new(kind: :max_turns, assistant_message: msg))
  end

  def first_message?
    @conversation.messages.empty?
  end

  def maybe_generate_memory
    count = @conversation.chat_messages.count
    GenerateMemoryJob.perform_later(@conversation.id) if count >= Memory::TRIGGER_COUNT && count % Memory::TRIGGER_COUNT == 0
  end

  # Genera un título a partir del primer prompt del user al segundo turno.
  # Excluye conversations hidden — las de Telegram tienen título fijo
  # "Telegram" y el reset del handler depende de eso para localizarlas.
  def maybe_update_title
    return if @conversation.hidden?
    return unless @conversation.chat_messages.count == TITLE_TRIGGER_COUNT

    first = @conversation.chat_messages.first.content.to_s.strip
    words = first.split
    title = words.first(8).join(" ")
    title = "#{title[0..59].rstrip}…" if title.length > 60
    title = title.presence || @conversation.title

    @conversation.update(title: title)
    @broadcaster.update_title(title)
  end
end
