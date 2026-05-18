# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Idempotency keys para endpoints de mutación. El cliente (un device ESP32 con
# red inestable, una app móvil, otra Mikhael federado) puede reintentar el
# mismo POST sin miedo a duplicar la acción: el segundo request con el mismo
# `Idempotency-Key` devuelve la respuesta cacheada en lugar de re-ejecutar
# la lógica.
#
# Patrón estándar (mismo que Stripe, Square, Plaid):
#  - Header: `Idempotency-Key: <client-generated UUID o hash>`
#  - Si no se envía → idempotency es opt-in, el endpoint funciona normal
#  - Si se envía y es nuevo → se ejecuta y se cachea la respuesta
#  - Si se envía y existe con MISMO request_hash → se devuelve la respuesta cacheada
#  - Si se envía y existe con DISTINTO request_hash → 409 conflict
#  - Si se envía y existe pero `completed_at` es null → 409 "in progress"
#
# TTL: 24h vía recurring Solid Queue job. Más allá no tiene sentido — un
# reintento de hace dos días ya no es un reintento.
class IdempotencyRecord < ApplicationRecord
  TTL = 24.hours

  # Owner puede ser User (API humana) o Device (acciones desde ESP32).
  belongs_to :owner, polymorphic: true

  validates :key,          presence: true, length: { maximum: 255 }
  validates :request_hash, presence: true

  scope :stale, -> { where("created_at < ?", TTL.ago) }

  # Estado lógico del registro (más útil que esparcir condiciones en la concern).
  def state
    completed_at.present? ? :completed : :in_progress
  end

  def completed?
    completed_at.present?
  end
end
