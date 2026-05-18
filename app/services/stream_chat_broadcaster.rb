# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Broadcaster del flujo de mensajes vía Server-Sent Events. El CLI mantiene
# una conexión SSE abierta a /api/v1/conversations/:id/messages/stream y este
# broadcaster traduce las "señales" que emite ProcessUserMessage a eventos
# JSON que el cliente consume token a token.
#
# Eventos emitidos:
#   data: {"chunk":"texto parcial"}        ← cada delta del AI durante streaming
#   data: {"done":true,"model":...}        ← fin del turno
#   data: {"title":"..."}                  ← cuando cambia el título de la conv
#   data: {"model":"..."}                  ← cuando el dispatcher migró a otro modelo
#   data: {"error":"..."}                  ← cancelación del turn
#
# La interfaz espeja ChatBroadcaster (Turbo). Los métodos que no aplican a
# SSE (placeholders visuales, append del user message — el CLI ya lo
# tipeó) son no-op.
class StreamChatBroadcaster
  def initialize(sse, conversation:)
    @sse          = sse
    @conversation = conversation
    @buffer       = +""
    @last_sent    = +""
  end

  # User messages no se reenvían (el user ya los tipeó en su CLI).
  # Assistant messages (de slash commands / intent routers) SÍ — el CLI
  # los espera como un chunk SSE + done para mostrarlos como cualquier
  # respuesta. provider="rails" le indica al cliente que no vino del AI.
  def append_message(message)
    return if message.nil?
    return unless message.role == "assistant"
    return if message.content.to_s.empty?

    @sse.write({ chunk: message.content }.to_json)
    @sse.write({ done: true, model: @conversation.model_id, provider: "rails" }.to_json)
  end

  # SSE no tiene "placeholder visual"; el cliente sabe que está esperando.
  def show_streaming_placeholder
    @buffer.clear
    @last_sent.clear
  end

  # ProcessUserMessage llama stream_chunk con el BUFFER ACUMULADO (no el
  # delta) porque Turbo update_to reemplaza el innerHTML — el web no
  # necesita delta. En SSE el cliente hace `print chunk` por evento, así
  # que mandarle el buffer acumulado se renderiza duplicado. Acá calculamos
  # el delta local.
  #
  # IMPORTANTE: PUM nos pasa la MISMA referencia de String que después muta
  # con `<<`. Si guardamos `@last_sent = @buffer`, ambos quedan apuntando
  # al mismo objeto y la próxima mutación de PUM "actualiza" @last_sent
  # también — el cálculo de delta queda permanentemente vacío y solo el
  # primer chunk llega al CLI. Usamos `dup` para fotografiar el contenido.
  # Por la misma razón, snapshot del buffer antes de operar.
  #
  # force_encoding("UTF-8"): los chunks vienen de Net::HTTP read_body como
  # ASCII-8BIT; JSON.generate alerta y a futuro fallará. Los providers
  # devuelven UTF-8 válido, sólo hay que reetiquetar.
  #
  # Además: si el AI está streameando JSON crudo de un tool call
  # (empieza con "{"), NO lo emitimos token-a-token — el CLI no puede
  # re-renderizar lo ya impreso. Esperamos a replace_streaming_placeholder
  # con el contenido final ya procesado por ToolCallExecutor.
  def stream_chunk(text)
    snapshot = text.to_s.dup.force_encoding("UTF-8")
    @buffer = snapshot
    return if streaming_tool_json?

    delta = snapshot.start_with?(@last_sent) ? snapshot[@last_sent.length..] : snapshot
    return if delta.to_s.empty?
    @last_sent = snapshot
    @sse.write({ chunk: delta }.to_json)
  end

  # Final del turn AI. Si no emitimos NADA durante el streaming (porque
  # era tool JSON y lo suprimimos), mandamos el contenido final completo
  # como un único chunk. Si streameamos parcial y ToolCallExecutor cambió
  # el final, mandamos el delta restante (o el reemplazo completo si
  # difiere demasiado).
  def replace_streaming_placeholder(message)
    final_content = message&.content.to_s.dup.force_encoding("UTF-8")
    last_sent     = @last_sent.dup.force_encoding("UTF-8")

    if last_sent.empty? && final_content.present?
      @sse.write({ chunk: final_content }.to_json)
    elsif final_content.present? && final_content != last_sent
      @sse.write({ replace: final_content }.to_json)
    end
    @sse.write({
      done:     true,
      model:    message&.model_id || @conversation.model_id,
      provider: message&.provider || @conversation.provider,
      content:  final_content
    }.to_json)
  end

  private

  def streaming_tool_json?
    @buffer.lstrip.start_with?("{")
  end

  # Abort: el AI falló o algo. El controller emitirá el error específico,
  # acá solo señalizamos cancelación.
  def remove_streaming_placeholder
    @sse.write({ cancelled: true }.to_json)
  end

  def update_title(title)
    @sse.write({ title: title.to_s }.to_json)
  end

  def update_model_selector
    @sse.write({ model: @conversation.model_id, provider: @conversation.provider }.to_json)
  end
end
