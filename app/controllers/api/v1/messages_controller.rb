# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Api
  module V1
    class MessagesController < BaseController
      include IdempotentRequest

      rate_limit to:     ENV.fetch("RATE_LIMIT_MESSAGES_PER_MIN", "30").to_i,
                 within: 1.minute,
                 by:     -> { Current.user&.id ? "u:#{Current.user.id}" : "ip:#{request.remote_ip}" },
                 with:   -> { render_rate_limit_exceeded(30, identifier: Current.user&.id&.to_s || request.remote_ip) },
                 store:  RATE_LIMIT_STORE,
                 only:   :create

      before_action :set_conversation

      def create
        with_idempotency(owner: Current.user) do
          result = CreateMessage.new.call(
            conversation: @conversation,
            content:      params.dig(:message, :content).to_s
          )

          result.either(
            ->(ai_response) { { status: :created, body: { content: ai_response.content, model: ai_response.model, provider: ai_response.provider } } },
            ->(error)       { { status: error_status(error), body: { error: error } } }
          )
        end
      end

      private

      def set_conversation
        @conversation = Current.user.conversations.find(params[:conversation_id])
      end

      def error_status(error)
        case error
        when :invalid_input        then :unprocessable_entity
        when :ollama_unavailable   then :service_unavailable
        when :all_models_exhausted then :service_unavailable
        when :rate_limited         then :too_many_requests
        when :invalid_api_key      then :unauthorized
        else :internal_server_error
        end
      end
    end
  end
end
