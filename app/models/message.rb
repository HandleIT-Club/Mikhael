# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
class Message < ApplicationRecord
  belongs_to :conversation

  # v3.1: agregamos "tool" para los mensajes con la observation de un tool_call
  # ejecutado. El LLM los ve en el contexto para decidir el próximo paso del
  # multi-turn loop.
  ROLES = %w[system user assistant tool].freeze

  validates :role, presence: true, inclusion: { in: ROLES }
  # content puede estar vacío en dos casos del multi-turn function calling:
  #   - role "tool": observation serializada del Executor (puede ser "{}").
  #   - role "assistant" con tool_calls: el AI emitió solo tool_calls sin texto.
  # Para todos los demás casos (user, system, assistant con reply final),
  # content sigue siendo obligatorio.
  #
  # Usamos `self[:tool_calls]` (acceso directo al attribute hash) en vez de
  # `tool_calls` (accessor) para que el validador no falle con NameError si
  # el schema cache de AR todavía no incluye la columna nueva (típicamente
  # en dev cuando el server está corriendo desde antes de la migración).
  validates :content, presence: true, unless: -> { role == "tool" || self[:tool_calls].present? }

  # tool_calls (assistant) es un JSON serializado del array OpenAI; tool_call_id
  # (tool) matchea con uno de esos calls. La aplicación serializa al persistir
  # (no usamos `serialize :tool_calls` porque tool_calls se asigna ya como
  # string JSON desde ProcessUserMessage para mantener el shape sin transformación).
  scope :ordered, -> { order(:created_at) }

  # Mensaje "para mandar al AI" — convierte el shape DB al shape que espera
  # OpenAiCompatibleClient#format_messages.
  def to_ai_payload
    case role
    when "tool"
      { role: "tool", tool_call_id: tool_call_id, content: content.to_s }
    when "assistant"
      payload = { role: "assistant", content: content.to_s }
      tcs = parsed_tool_calls
      payload[:tool_calls] = tcs if tcs.any?
      payload
    else
      { role: role, content: content }
    end
  end

  def parsed_tool_calls
    return [] if tool_calls.blank?
    JSON.parse(tool_calls)
  rescue JSON::ParserError
    []
  end
end
