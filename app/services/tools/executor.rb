# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Tools
  # Ejecuta UN tool_call (el shape OpenAI: { "id", "type", "function": { "name", "arguments" } })
  # y devuelve un observation hash que volverá al LLM como mensaje role="tool".
  #
  # Pipeline:
  #   1. Parsear args (JSON string → Hash)
  #   2. Tools::Policy.authorize! (whitelist actions, ownership futuro)
  #   3. Resolver el handler en Tools::Registry
  #   4. Crear ToolCallLog (append-only) ANTES de la ejecución → audit incluso si crashea
  #   5. Ejecutar el handler
  #   6. Updateamos NADA del log — si hay update mid-flight, hacemos nuevo log
  #
  # Observation siempre incluye `tool_call_id` para que el LLM matche la
  # respuesta a su call. Si falla, devuelve { tool_call_id, error: "msg" }.
  class Executor
    class << self
      def call(tool_call, user:, surface:, conversation:)
        name = tool_call.dig("function", "name").to_s
        args = parse_args(tool_call.dig("function", "arguments"))
        id   = tool_call["id"]
        started = Time.current

        begin
          Tools::Policy.authorize!(user: user, tool_name: name, args: args)
          handler = Tools::Registry.handler_for(name).new(user: user, surface: surface, conversation: conversation)
          result  = handler.call(args)

          ToolCallLog.create!(
            user:         user,
            conversation: conversation,
            tool_name:    name,
            args:         args,
            result:       result,
            latency_ms:   elapsed_ms(started)
          )

          { tool_call_id: id, result: result }
        rescue Tools::Policy::Unauthorized => e
          log_error(user: user, conversation: conversation, name: name, args: args, error: e, started: started)
          { tool_call_id: id, error: "unauthorized: #{e.message}" }
        rescue StandardError => e
          Rails.logger.error("Tools::Executor crash en #{name}: #{e.class} — #{e.message}")
          log_error(user: user, conversation: conversation, name: name, args: args, error: e, started: started)
          { tool_call_id: id, error: "execution_failed: #{e.message}" }
        end
      end

      private

      # arguments viene del LLM como string JSON. Si está vacío o malformado,
      # devolvemos {} — el handler decide si eso es válido o devuelve error.
      def parse_args(raw)
        return {} if raw.blank?
        raw = raw.to_s
        JSON.parse(raw)
      rescue JSON::ParserError
        # No raisear: si el LLM emitió arguments malformados, queremos
        # registrarlo y dejar que el handler/policy reporten al modelo.
        # El raw queda en ToolCallLog#args.
        { "_raw" => raw, "_parse_error" => true }
      end

      def log_error(user:, conversation:, name:, args:, error:, started:)
        ToolCallLog.create!(
          user:         user,
          conversation: conversation,
          tool_name:    name,
          args:         args,
          error:        "#{error.class}: #{error.message}",
          latency_ms:   elapsed_ms(started)
        )
      rescue ActiveRecord::RecordInvalid => e
        Rails.logger.error("Tools::Executor: no se pudo persistir ToolCallLog: #{e.message}")
      end

      def elapsed_ms(started)
        ((Time.current - started) * 1000).to_i
      end
    end
  end
end
