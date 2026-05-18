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
  end

  # Cada chunk acumula en buffer y se emite como evento. El llamador pasa
  # el buffer completo acumulado (no el delta), igual que ChatBroadcaster.
  def stream_chunk(text)
    delta = text.to_s
    return if delta.empty?
    @buffer = delta
    @sse.write({ chunk: delta }.to_json)
  end

  # Final del turn AI: emitimos `done` con el modelo final (que puede haber
  # cambiado por fallback del dispatcher).
  def replace_streaming_placeholder(message)
    @sse.write({
      done:     true,
      model:    message&.model_id || @conversation.model_id,
      provider: message&.provider || @conversation.provider,
      content:  message&.content
    }.to_json)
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
