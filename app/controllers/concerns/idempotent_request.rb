# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html

# Hace idempotente un endpoint de mutación si el cliente envía el header
# `Idempotency-Key`. Si no lo envía, el endpoint corre normal (idempotency
# es opt-in del cliente, no obligatorio).
#
# Uso típico (action de controller):
#
#   def create
#     with_idempotency(owner: current_user) do
#       result = do_the_thing
#       { status: :created, body: { id: result.id, ok: true } }
#     end
#   end
#
# El bloque DEBE devolver un hash con `:status` (símbolo o entero) y `:body`
# (cualquier cosa que `render json:` acepte). La concern maneja el render.
#
# Ver IdempotencyRecord para el modelo de datos y reglas de caching.
module IdempotentRequest
  extend ActiveSupport::Concern

  HEADER = "Idempotency-Key".freeze

  private

  def with_idempotency(owner:)
    key = request.headers[HEADER].to_s.strip
    # Sin header → modo no-idempotente: ejecutar y renderear directo.
    return execute_and_render { yield } if key.blank?

    request_hash = Digest::SHA256.hexdigest(request.raw_post.to_s)

    existing = IdempotencyRecord.find_by(owner: owner, key: key)
    if existing
      if existing.request_hash != request_hash
        return render json: { error: "idempotency_key_conflict" }, status: :conflict
      end

      unless existing.completed?
        # Otro proceso está sirviendo este key — el cliente debe reintentar.
        return render json: { error: "idempotency_in_progress" }, status: :conflict
      end

      # Replay: devolvemos la respuesta cacheada exactamente igual.
      return render json: parse_body(existing.response_body), status: existing.response_status
    end

    # Nuevo key — creamos el record en estado "in_progress" (sin completed_at),
    # ejecutamos el bloque, y al final guardamos la respuesta. Si dos requests
    # entran a la vez con el mismo key, el unique index ataja al segundo y
    # ActiveRecord::RecordNotUnique se rescata como "in_progress".
    record = IdempotencyRecord.create!(
      owner:        owner,
      key:          key,
      request_hash: request_hash
    )

    response = yield
    status_int = Rack::Utils.status_code(response[:status])
    body_json  = response[:body].to_json
    record.update!(response_status: status_int, response_body: body_json, completed_at: Time.current)
    render json: response[:body], status: response[:status]
  rescue ActiveRecord::RecordNotUnique
    # Race: otro proceso ganó el insert con el mismo (owner, key). El cliente
    # debe reintentar; la próxima vez encontrará el record completo.
    render json: { error: "idempotency_in_progress" }, status: :conflict
  end

  def execute_and_render
    response = yield
    render json: response[:body], status: response[:status]
  end

  def parse_body(raw)
    return {} if raw.blank?
    JSON.parse(raw)
  rescue JSON::ParserError
    {}
  end
end
