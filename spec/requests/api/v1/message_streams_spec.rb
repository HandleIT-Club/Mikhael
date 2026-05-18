require "rails_helper"

RSpec.describe "Api::V1::MessageStreams", type: :request do
  let(:user)         { create(:user) }
  let(:conversation) { create(:conversation, user: user) }
  let(:headers) do
    {
      "Authorization" => "Bearer #{user.api_token}",
      "Content-Type"  => "application/json",
      "Accept"        => "text/event-stream"
    }
  end

  def post_stream(content)
    post "/api/v1/conversations/#{conversation.id}/messages/stream",
         params:  { message: { content: content } }.to_json,
         headers: headers
  end

  describe "POST /api/v1/conversations/:id/messages/stream" do
    context "intercept determinístico (sin tocar al AI)" do
      it "'qué hora es' responde con la hora real desde Ruby (no del AI)" do
        # Si el AI fuera llamado, este stub fallaría — verificamos que NO se invoca.
        expect(Ai::Dispatcher).not_to receive(:for)

        post_stream("qué hora es?")

        expect(response).to have_http_status(:ok)
        # El body SSE contiene chunks "data: {...}"; chequeamos que mencione hora.
        expect(response.body).to match(/Son las \*?\d{2}:\d{2}/)
        # Provider rails (no un LLM)
        expect(response.body).to include('"provider":"rails"')
        # Y se persistió el assistant message
        expect(conversation.messages.where(role: "assistant").last.content).to match(/Son las/)
      end

      it "'cómo están los dispositivos' responde lista REAL desde DB, no del AI" do
        create(:device, user: user, name: "Riego", device_id: "esp32_riego") if Device.method_defined?(:user=)
        create(:device, name: "Riego", device_id: "esp32_riego") unless Device.method_defined?(:user=)

        expect(Ai::Dispatcher).not_to receive(:for)
        post_stream("cómo están mis dispositivos")

        expect(response.body).to include("Riego").or include("esp32_riego")
        expect(response.body).to include('"provider":"rails"')
      end
    end

    context "AI streaming (no matchea router determinístico)" do
      let(:mock_client) { instance_double(Ai::RubyLlmClient) }
      let(:ai_response) { AiResponse.new(content: "Hola!", model: "llama-3.3-70b-versatile", provider: "groq") }

      before do
        allow(OllamaModels).to receive(:installed).and_return([])
        allow(Ai::Dispatcher).to receive(:for).and_return(mock_client)
        allow(mock_client).to receive(:stream) { |**| Dry::Monads::Success(ai_response) }
      end

      it "delega al AI cuando no hay intent determinístico" do
        post_stream("contame un chiste")
        expect(mock_client).to have_received(:stream)
        expect(response.body).to include('"provider":"groq"')
      end

      it "persiste el user message ANTES del AI (no doble persist en CreateMessage)" do
        expect { post_stream("contame un chiste") }
          .to change { conversation.messages.where(role: "user").count }.by(1)
      end
    end

    context "validación" do
      it "rechaza content vacío con 422" do
        post_stream("")
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "rechaza sin Bearer token con 401" do
        post "/api/v1/conversations/#{conversation.id}/messages/stream",
             params:  { message: { content: "hola" } }.to_json,
             headers: { "Content-Type" => "application/json" }
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end
end
