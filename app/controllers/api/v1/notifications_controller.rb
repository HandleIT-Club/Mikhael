# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Api
  module V1
    # GET /api/v1/notifications?since=<id>
    #
    # Endpoint que el CLI consume cada N segundos para enterarse de eventos
    # (reminders disparados, responses de devices, etc.) que normalmente irían
    # a Telegram. Si el user NO tiene telegram_chat_id, esta es la ÚNICA vía
    # de entrega — antes esos reminders se logueaban un warn y se perdían.
    #
    # Filtros:
    #   - solo notifications del current_user
    #   - solo las que aún no fueron entregadas al CLI (cli_delivered_at IS NULL)
    #   - opcional: id > since (paginación incremental)
    #
    # Side-effect: al servir, marca cli_delivered_at = now para todas las que
    # devuelve. Polling repetido sin nuevas notifs devuelve [].
    class NotificationsController < BaseController
      MAX_PER_PAGE = 100

      def index
        scope = Current.user.notifications.for_cli_pending
        scope = scope.where("id > ?", params[:since].to_i) if params[:since].present?
        notifications = scope.limit(MAX_PER_PAGE).to_a

        if notifications.any?
          Notification.where(id: notifications.map(&:id))
                      .update_all(cli_delivered_at: Time.current, updated_at: Time.current)
        end

        render json: {
          notifications: notifications.map { |n| serialize(n) },
          count:         notifications.size
        }
      end

      private

      def serialize(notification)
        {
          id:         notification.id,
          kind:       notification.kind,
          payload:    notification.payload,
          created_at: notification.created_at.iso8601
        }
      end
    end
  end
end
