# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Api
  module V1
    # Endpoint SSE para streaming de respuestas al CLI.
    # POST /api/v1/conversations/:conversation_id/messages/stream
    # Devuelve text/event-stream con eventos:
    #   data: {"chunk":"texto"}
    #   data: {"done":true,"model":"...","provider":"..."}
    #   data: {"error":"..."}
    class MessageStreamsController < BaseController
      include ActionController::Live

      rate_limit to:     ENV.fetch("RATE_LIMIT_MESSAGES_PER_MIN", "30").to_i,
                 within: 1.minute,
                 by:     -> { Current.user&.id ? "u:#{Current.user.id}" : "ip:#{request.remote_ip}" },
                 with:   -> { render_rate_limit_exceeded(30, identifier: Current.user&.id&.to_s || request.remote_ip) },
                 store:  RATE_LIMIT_STORE,
                 only:   :create

      before_action :set_conversation

      def create
        content = params.dig(:message, :content).to_s
        if content.strip.empty?
          render json: { error: "content es requerido" }, status: :unprocessable_content
          return
        end

        response.headers["Content-Type"]      = "text/event-stream"
        response.headers["Cache-Control"]     = "no-cache"
        response.headers["X-Accel-Buffering"] = "no"

        sse = SSE.new(response.stream, retry: 300, event: "message")

        # El CLI delega TODO el flow a ProcessUserMessage — mismo orden que
        # el web (CommandRouter → MessageIntentRouter → AI → ToolCallExecutor).
        # El broadcaster traduce cada señal a eventos SSE consumibles desde
        # bin/mikhael. Así el CLI hereda gratis cualquier robustez nueva que
        # se agregue al flow.
        broadcaster = StreamChatBroadcaster.new(sse, conversation: @conversation)
        result      = ProcessUserMessage.new(
          conversation: @conversation,
          user:         Current.user,
          broadcaster:  broadcaster,
          surface:      :cli
        ).call(content)

        # ProcessUserMessage devuelve Failure solo en condiciones excepcionales
        # (invalid_input ya lo cubrimos arriba; ai_error si todos los providers
        # fallaron). El broadcaster ya emitió los eventos apropiados;
        # acá garantizamos un cierre limpio del stream.
        result.either(
          ->(_outcome) { nil },
          ->(error)    { sse.write({ error: error.to_s }.to_json) }
        )
      rescue ActionController::Live::ClientDisconnected
        # El cliente cerró la conexión — normal, no es un error.
        Rails.logger.info("SSE client disconnected for conversation #{@conversation&.id}")
      ensure
        sse&.close
      end

      private

      def set_conversation
        @conversation = Current.user.conversations.find(params[:conversation_id])
      end
    end
  end
end
