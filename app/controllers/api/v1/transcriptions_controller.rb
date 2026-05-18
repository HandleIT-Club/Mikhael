# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
module Api
  module V1
    # POST /api/v1/transcription
    #
    # Endpoint puro de transcripción para clientes que autentican con Bearer
    # token (CLI, Telegram bot, apps móviles futuras). Espeja la lógica del
    # MessagesController#transcribe del web pero sin CSRF y sin sesión, lo
    # cual hacía que el CLI viera "422 InvalidAuthenticityToken" con HTML
    # en lugar de JSON.
    #
    # No depende de conversation_id — el caller decide qué hacer con el
    # texto resultante (el CLI lo inserta como mensaje en la conversación
    # actual via su propio flow normal).
    class TranscriptionsController < BaseController
      include Dry::Monads[:result]

      def create
        file = params[:audio]
        return render json: { error: "no_audio" }, status: :bad_request if file.blank?

        validation = Ai::WhisperUploadValidator.validate_uploaded_file(file)
        unless validation.ok?
          Rails.logger.warn("Api::V1::TranscriptionsController: rechazado upload (#{validation.reason}) size=#{file.try(:size)} mime=#{file.try(:content_type)}")
          return render json: { error: validation.reason.to_s }, status: :unprocessable_content
        end

        case Ai::WhisperClient.new.transcribe(file.read, filename: file.original_filename, language: AssistantContext.language)
        in Success(text)
          render json: { text: text }
        in Failure(:rate_limited)
          render json: { error: "rate_limited" }, status: :too_many_requests
        in Failure(:whisper_unavailable)
          render json: { error: "unavailable" }, status: :service_unavailable
        else
          render json: { error: "failed" }, status: :unprocessable_content
        end
      end
    end
  end
end
