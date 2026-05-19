# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
#
# Audit log inmutable de cada ejecución de tool del agente. Append-only:
# Tools::Executor crea uno por cada tool_call que pasa por su policy + handler.
#
# Sin updated_at — no se actualiza nunca después de crear. Si necesitamos
# corregir algo, hacemos un nuevo log con una nota de corrección, no editamos
# el original. Eso es lo que garantiza la inmutabilidad para auditoría.
class CreateToolCallLogs < ActiveRecord::Migration[8.1]
  def change
    create_table :tool_call_logs do |t|
      t.references :user, null: false, foreign_key: true
      t.references :conversation, null: true, foreign_key: true

      t.string :tool_name, null: false
      # args/result/error van como text con JSON serializado por la app.
      # SQLite no tiene tipo JSON nativo pero Rails 8 puede serializar a string.
      t.text   :args,       null: false
      t.text   :result,     null: true
      t.text   :error,      null: true
      t.integer :latency_ms, null: false, default: 0

      t.datetime :created_at, null: false
      # NO updated_at — append-only.
    end

    add_index :tool_call_logs, :tool_name
    add_index :tool_call_logs, :created_at
  end
end
