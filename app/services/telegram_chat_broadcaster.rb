# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Broadcaster del flujo de mensajes vía Telegram. Telegram no soporta
# streaming chunk-by-chunk razonablemente (cada edit del mensaje gasta
# rate limit y se ve feo): acumulamos los chunks en buffer y mandamos UN
# único mensaje cuando el turn finaliza.
#
# La interfaz espeja ChatBroadcaster. Los métodos que no aplican a Telegram
# (UI updates como title/model selector) son no-op.
class TelegramChatBroadcaster
  def initialize(chat_id:)
    @chat_id = chat_id
    @buffer  = +""
  end

  # User messages no se reenvían (el user ya los tipeó en Telegram).
  # Assistant messages (de slash commands / intent routers) SÍ — esos
  # nacen en Rails y necesitan llegar al chat.
  def append_message(message)
    return if message.nil?
    return unless message.role == "assistant"
    return if message.content.to_s.empty?

    TelegramClient.send_message(message.content, chat_id: @chat_id)
  end

  # No mostramos "typing..." indicator — overhead innecesario para v2.5.
  # Cuando v3 quiera UX más fino, Telegram tiene sendChatAction.
  def show_streaming_placeholder
    @buffer.clear
  end

  # Acumulamos en buffer; el envío real va en replace_streaming_placeholder.
  def stream_chunk(text)
    @buffer = text.to_s
  end

  # Fin del turn AI: mandamos UN único mensaje. Si el caller sobreescribió
  # el message.content (caso ToolCallExecutor con reply formateado), usamos
  # ese; si no, el buffer acumulado.
  def replace_streaming_placeholder(message)
    text = message&.content.presence || @buffer
    TelegramClient.send_message(text, chat_id: @chat_id) if text.present?
  end

  def remove_streaming_placeholder
    # Caso error/dedup: el caller (ProcessUserMessage) ya emitió el reply
    # apropiado o silenció. No mandamos nada extra.
  end

  def update_title(_title)
    # Telegram no tiene "título" visible — no aplica.
  end

  def update_model_selector
    # Idem: no hay UI de selector en Telegram.
  end
end
