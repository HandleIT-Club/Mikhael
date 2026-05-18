# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Carrier de una respuesta del modelo. Antes solo cargaba `content` porque el
# único output era texto plano (con tool_calls embebidos como JSON crudo en el
# string). v3.1 introduce function calling nativo: el provider devuelve
# `tool_calls` como array estructurado separado del content, y `finish_reason`
# indica si el AI quiere ejecutar tools ("tool_calls") o ya terminó ("stop").
#
# Shape de cada tool_call (OpenAI-compatible):
#   { "id" => "call_abc123",
#     "type" => "function",
#     "function" => { "name" => "list_devices", "arguments" => "{...json...}" } }
#
# Los `arguments` vienen como STRING JSON (no Hash) — el Executor lo parsea.
# Esto es el contrato OpenAI y todos los providers compatibles lo respetan.
AiResponse = Data.define(:content, :model, :provider, :tool_calls, :finish_reason)

class AiResponse
  # Defaults para backwards compat con call-sites que solo pasan content/model/provider.
  # super delega al initialize que Data.define genera (acepta kwargs posicionales).
  def initialize(content:, model:, provider:, tool_calls: [], finish_reason: "stop")
    super(content: content, model: model, provider: provider, tool_calls: tool_calls, finish_reason: finish_reason)
  end

  def has_tool_calls?
    !tool_calls.nil? && !tool_calls.empty?
  end
end
