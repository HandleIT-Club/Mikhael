# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Tools
  # Autorización per-tool-call. Centraliza la decisión "este user puede
  # ejecutar este tool con estos args en este momento?" antes de que el
  # handler haga nada.
  #
  # Hoy (v3.1) las reglas son:
  #   * list_devices    — todos los users autenticados pueden listar.
  #   * create_reminder — un user solo puede crear recordatorios propios
  #                       (el handler usa current_user, no acepta user_id en args).
  #   * call_device     — el device tiene que existir Y la `action` que se va
  #                       a ejecutar debe estar en `device.actions_list`. Sin
  #                       ese whitelist el LLM podría inventar acciones que el
  #                       firmware no espera (ej: "format_disk").
  #
  # v3.3 sumará chequeos contra DevicePermission cuando exista multi-user con
  # ACL. Hoy todos los users tienen acceso a todos los devices.
  #
  # Cualquier autorización fallida raisea Tools::Policy::Unauthorized — el
  # Executor lo captura y deja constancia en ToolCallLog con el error.
  class Policy
    class Unauthorized < StandardError; end

    class << self
      def authorize!(user:, tool_name:, args:)
        raise Unauthorized, "user_required" unless user

        case tool_name.to_s
        when "list_devices"      then :ok
        when "create_reminder"   then authorize_create_reminder!(args)
        when "call_device"       then authorize_call_device!(args)
        else
          raise Unauthorized, "unknown_tool: #{tool_name}"
        end
      end

      private

      def authorize_call_device!(args)
        device_id = args["device_id"].to_s
        raise Unauthorized, "device_id_required" if device_id.blank?

        device = Device.find_by(device_id: device_id)
        raise Unauthorized, "device_not_found: #{device_id}" unless device

        action = args["action"].to_s
        return :ok if action.blank?  # call_device sin action específica → DispatchAction lo resuelve.

        unless device.actions_list.include?(action)
          raise Unauthorized, "action_not_whitelisted: #{action} (device #{device_id} solo permite: #{device.actions_list.join(', ')})"
        end

        :ok
      end

      def authorize_create_reminder!(args)
        # El handler usa current_user — el LLM no puede crear reminders en
        # nombre de otro user. Si en el futuro args incluye user_id, validar acá.
        when_str = args["scheduled_for"].to_s + args["when"].to_s + args["context"].to_s
        if when_str.blank? && args["message"].to_s.length < 2
          raise Unauthorized, "create_reminder_missing_data"
        end

        :ok
      end
    end
  end
end
