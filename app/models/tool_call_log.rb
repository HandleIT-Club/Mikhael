# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Registro append-only de cada tool call ejecutado por el agente. La idea es
# que cualquier auditoría posterior (legal, de seguridad, o simplemente
# "qué hizo Mikhael ayer a las 3am") tenga una fuente de verdad inmutable.
#
# Lo crea Tools::Executor — siempre, antes y después de invocar al handler.
# Si el handler falla, queda registrado con `error` populado. Si succeed,
# queda registrado con `result`.
#
# Lo de "append-only" se enforce de tres lados:
#   1. La tabla no tiene `updated_at` (no hay forma de mostrar que fue editado).
#   2. `before_destroy` raises — `destroy` y `delete_all` no funcionan.
#   3. `before_update` raises — `update` y `update_all` no funcionan.
#
# args/result/error se almacenan como JSON serializado. SQLite no tiene tipo
# JSON nativo, pero `serialize :args, coder: JSON` le da semántica de hash.
class ToolCallLog < ApplicationRecord
  belongs_to :user
  belongs_to :conversation, optional: true

  serialize :args,   coder: JSON
  serialize :result, coder: JSON

  validates :tool_name, presence: true
  # args puede ser hash vacío ({}) — es válido para tools sin parámetros
  # como list_devices. Solo prohibimos nil (la columna es NOT NULL en DB).
  validate :args_must_not_be_nil

  # Append-only: cualquier intento de mutación post-create explota fuerte
  # para que un bug futuro NO pueda silenciosamente reescribir el audit log.
  before_update  { raise ActiveRecord::ReadOnlyRecord, "ToolCallLog es append-only" }
  before_destroy { raise ActiveRecord::ReadOnlyRecord, "ToolCallLog es append-only" }

  scope :recent, -> { order(created_at: :desc) }

  private

  def args_must_not_be_nil
    errors.add(:args, "no puede ser nil") if args.nil?
  end
end
