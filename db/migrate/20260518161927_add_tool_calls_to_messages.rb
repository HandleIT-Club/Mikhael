# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
#
# v3.1 function calling: el modelo emite tool_calls como parte de un assistant
# message, y luego Mikhael responde con messages de role "tool" linkados al
# tool_call_id correspondiente. Esto requiere:
#
#   - `tool_calls`     en assistant messages (JSON array de tool_calls que emitió el AI)
#   - `tool_call_id`   en tool messages (matchea el id del tool_call al que responden)
#
# Ambas columnas son nullable porque la mayoría de los messages (user, system,
# assistant SIN tool calls) no las necesitan. Esto preserva la simplicidad
# del modelo para conversaciones que no usan function calling.
class AddToolCallsToMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :messages, :tool_calls,   :text,   null: true
    add_column :messages, :tool_call_id, :string, null: true

    # Indexamos tool_call_id por si necesitamos buscar "el tool message que
    # respondió a este call_id". Poco común pero útil para auditoría.
    add_index :messages, :tool_call_id
  end
end
