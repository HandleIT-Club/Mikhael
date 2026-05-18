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

        # Persistimos el user message acá para que los routers determinísticos
        # (CommandRouter / MessageIntentRouter) puedan responder sin llamar a
        # CreateMessage. Antes CreateMessage hacía esto internamente y el
        # CLI nunca tocaba los routers — el AI alucinaba "no sé qué hora
        # es" aunque el system prompt tuviera la hora. Web sí los chequea
        # vía ProcessUserMessage; ahora el CLI también.
        user_msg = @conversation.messages.create!(role: "user", content: content)

        # 1) Slash commands (/dispositivos, /zona ...)
        if (cmd = CommandRouter.handle(content, user: Current.user, conversation: @conversation))
          write_deterministic(sse, cmd.reply)
          return
        end

        # 2) Intent router (qué hora es, cómo están los devices, ...)
        if (intent = MessageIntentRouter.intercept(content))
          write_deterministic(sse, intent.reply, persist: intent.assistant_persist)
          return
        end

        # 3) AI streaming. Pasamos system_prompt explícito de la surface :cli
        # (igual que ProcessUserMessage en web), así el AI tiene dynamic_prompt
        # con hora y reglas anti-alucinación.
        context = AssistantContext.for(:cli)
        result  = CreateMessage.new.call(
          conversation:  @conversation,
          content:       content,
          user_message:  user_msg,
          system_prompt: context.build,
          primer:        context.primer,
          on_chunk:      ->(chunk) { sse.write({ chunk: chunk }.to_json) }
        )

        result.either(
          ->(ai_response) { sse.write({ done: true, model: ai_response.model, provider: ai_response.provider }.to_json) },
          ->(error)       { sse.write({ error: error.to_s }.to_json) }
        )
      rescue ActionController::Live::ClientDisconnected
        # El cliente cerró la conexión — normal, no es un error.
        Rails.logger.info("SSE client disconnected for conversation #{@conversation&.id}")
      ensure
        sse&.close
      end

      private

      # Persiste el assistant reply y lo manda como un único SSE chunk + done.
      # Para flujos determinísticos sin AI (router de intents, slash commands).
      def write_deterministic(sse, reply, persist: nil)
        @conversation.messages.create!(role: "assistant", content: persist || reply)
        sse.write({ chunk: reply }.to_json)
        sse.write({ done: true, model: @conversation.model_id, provider: "rails" }.to_json)
      end

      def set_conversation
        @conversation = Current.user.conversations.find(params[:conversation_id])
      end
    end
  end
end
