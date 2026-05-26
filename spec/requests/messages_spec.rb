require "rails_helper"

RSpec.describe "Web MessagesController", type: :request do
  let(:user)         { create(:user) }
  let(:conversation) { create(:conversation, user: user) }
  let(:mock_client)  { instance_double(Ai::RubyLlmClient) }
  let(:ai_content)   { "respuesta del AI" }
  let(:ai_response)  { AiResponse.new(content: ai_content, model: "m", provider: "p") }

  before do
    allow(OllamaModels).to receive(:installed).and_return([])
    stub_ai_provider!
    allow(Ai::Dispatcher).to receive(:for).and_return(mock_client)
    allow(mock_client).to receive(:chat).and_return(Dry::Monads::Success(ai_response))
    allow(mock_client).to receive(:stream).and_return(Dry::Monads::Success(ai_response))
    allow(Turbo::StreamsChannel).to receive(:broadcast_append_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_update_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_remove_to)

    sign_in_as(user)
  end

  def post_message(text)
    post conversation_messages_path(conversation),
         params:  { message: { content: text } },
         headers: { "Accept" => "text/vnd.turbo-stream.html" }
  end

  describe "slash commands" do
    it "/dispositivos no llama al AI y persiste un assistant message" do
      create(:device, device_id: "esp32_riego", name: "Riego")
      expect { post_message("/dispositivos") }.to change(conversation.messages, :count).by(2)  # user + assistant
      expect(mock_client).not_to have_received(:chat)
      expect(mock_client).not_to have_received(:stream)
      expect(conversation.messages.last.content).to include("Riego")
    end

    it "/zona setea la zona y persiste la confirmación" do
      post_message("/zona Buenos Aires")
      expect(Setting.get_for(user, "user_timezone")).to eq("Buenos Aires")
      expect(conversation.messages.last.content).to match(/configurada/i)
    end

    it "/recordatorios lista los pendientes del user" do
      create(:reminder, user: user, message: "test")
      post_message("/recordatorios")
      expect(conversation.messages.last.content).to include("test")
    end
  end

  describe "intent router" do
    it "'qué hora es' responde determinístico, sin tocar al AI" do
      post_message("qué hora es")
      expect(mock_client).not_to have_received(:chat)
      expect(mock_client).not_to have_received(:stream)
      expect(conversation.messages.last.content).to match(/Son las/)
    end

    it "'cómo están los dispositivos' responde con la lista real, no con alucinaciones del AI" do
      create(:device, device_id: "esp32_cerradura", name: "Cerradura")
      post_message("cómo están los dispositivos")
      expect(mock_client).not_to have_received(:chat)
      expect(mock_client).not_to have_received(:stream)
      # El persist es un resumen corto para la conversación; lo importante
      # es que vino de Rails (no del AI) y menciona el device real.
      expect(conversation.messages.last.content).to include("Cerradura")
    end
  end

  describe "tool call execution (v3.1: function calling nativo)" do
    context "call_device" do
      # last_seen_at reciente: el handler no encola si está offline.
      let(:device) { create(:device, device_id: "esp32_riego", name: "Riego", actions: %w[open_valve close_valve], last_seen_at: 30.seconds.ago) }

      # v3.1: el AI emite tool_calls en su propio campo, no en content.
      # Primer turno: AI llama call_device con action explícita.
      # Segundo turno: AI ve la observation y responde texto natural.
      let(:tool_call_response) {
        AiResponse.new(
          content:    "",
          model:      "llama-3.3-70b-versatile",
          provider:   "groq",
          tool_calls: [
            { "id" => "call_1", "type" => "function",
              "function" => { "name" => "call_device",
                              "arguments" => { device_id: "esp32_riego", action: "open_valve", value: 30 }.to_json } }
          ],
          finish_reason: "tool_calls"
        )
      }
      let(:final_response) {
        AiResponse.new(content: "Listo, abrí el riego 30 segundos.", model: "llama-3.3-70b-versatile", provider: "groq")
      }

      before do
        device
        allow(MqttPublisher).to receive(:publish)
        # Multi-turn loop: primer stream() devuelve tool_calls, segundo el reply final.
        stream_responses = [ Dry::Monads::Success(tool_call_response), Dry::Monads::Success(final_response) ]
        allow(mock_client).to receive(:stream) { stream_responses.shift }
      end

      it "ejecuta call_device tool y publica al MQTT (no muestra JSON crudo)" do
        perform_enqueued_jobs { post_message("abrí el riego") }
        expect(MqttPublisher).to have_received(:publish).with(device, hash_including(action: "open_valve"))
        # El assistant message DISPLAYABLE es el reply final, no la observation
        last_displayable = conversation.displayable_messages.where(role: "assistant").last
        expect(last_displayable.content).to include("abrí el riego")
        expect(last_displayable.content).not_to include('"tool":"call_device"')
      end

      it "queda registrado en ToolCallLog (audit append-only)" do
        expect { perform_enqueued_jobs { post_message("abrí el riego") } }.to change(ToolCallLog, :count).by(1)
        log = ToolCallLog.last
        expect(log.tool_name).to eq("call_device")
        expect(log.args).to include("device_id" => "esp32_riego", "action" => "open_valve")
        expect(log.error).to be_nil
      end
    end

    context "create_reminder" do
      let(:ai_content) do
        %({"tool":"create_reminder","scheduled_for":"#{5.minutes.from_now.utc.iso8601}","message":"llamar al doctor","kind":"notify","device_id":null})
      end

      it "crea el Reminder y encola el job" do
        expect { post_message("recordame en 5 minutos llamar al doctor") }
          .to change(Reminder, :count).by(1).and have_enqueued_job(ExecuteReminderJob)
      end

      it "persiste un assistant message con la confirmación (no JSON crudo)" do
        post_message("recordame en 5 minutos llamar al doctor")
        last = conversation.messages.where(role: "assistant").last
        expect(last.content).to include("Recordatorio")
        expect(last.content).not_to include('"tool":"create_reminder"')
      end
    end

    context "AI omite el tool pero el user pidió un recordatorio" do
      let(:ai_content) { "¡Claro! Te aviso en 1 hora." }  # chat text, sin tool

      it "fallback determinístico: crea el Reminder igual" do
        expect { post_message("podrías recordarme en 1 hora hacer las empanadas?") }
          .to change(Reminder, :count).by(1)
      end
    end
  end

  describe "chat normal (sin tool ni intent ni comando)" do
    let(:ai_content) { "¡Hola! ¿En qué te ayudo?" }

    it "guarda el mensaje del AI tal cual" do
      post_message("hola mikhael")
      expect(conversation.messages.last.content).to eq(ai_content)
    end
  end

  describe "validación" do
    it "rechaza mensajes vacíos" do
      post_message("   ")
      expect(conversation.messages).to be_empty
    end
  end

  describe "POST transcribe (voz)" do
    let(:whisper)    { instance_double(Ai::WhisperClient) }
    let(:audio_file) { Rack::Test::UploadedFile.new(StringIO.new("fake-audio"), "audio/webm", true, original_filename: "voice.webm") }

    before do
      allow(Ai::WhisperClient).to receive(:new).and_return(whisper)
    end

    def post_audio(file = audio_file)
      post transcribe_conversation_messages_path(conversation),
           params: { audio: file }
    end

    it "devuelve el texto transcripto con 200" do
      allow(whisper).to receive(:transcribe).and_return(Dry::Monads::Success("apagá la luz"))
      post_audio
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["text"]).to eq("apagá la luz")
    end

    it "devuelve 429 cuando Whisper alcanza el límite diario" do
      allow(whisper).to receive(:transcribe).and_return(Dry::Monads::Failure(:rate_limited))
      post_audio
      expect(response).to have_http_status(:too_many_requests)
      expect(JSON.parse(response.body)["error"]).to eq("rate_limited")
    end

    it "devuelve 503 cuando Whisper no está configurado" do
      allow(whisper).to receive(:transcribe).and_return(Dry::Monads::Failure(:whisper_unavailable))
      post_audio
      expect(response).to have_http_status(:service_unavailable)
      expect(JSON.parse(response.body)["error"]).to eq("unavailable")
    end

    it "devuelve 422 cuando la transcripción falla" do
      allow(whisper).to receive(:transcribe).and_return(Dry::Monads::Failure(:ai_error))
      post_audio
      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(response.body)["error"]).to eq("failed")
    end

    it "devuelve 400 si no se envía audio" do
      post transcribe_conversation_messages_path(conversation)
      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body)["error"]).to eq("no_audio")
    end

    it "rechaza con 422 si el archivo supera el tamaño máximo (defensa anti-OOM)" do
      allow(Ai::WhisperUploadValidator).to receive(:validate_uploaded_file)
        .and_return(Ai::WhisperUploadValidator::Result.new(ok: false, reason: :too_large))
      post_audio
      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(response.body)["error"]).to eq("too_large")
    end

    it "rechaza con 422 si el MIME no está en el allowlist" do
      allow(Ai::WhisperUploadValidator).to receive(:validate_uploaded_file)
        .and_return(Ai::WhisperUploadValidator::Result.new(ok: false, reason: :bad_mime))
      post_audio
      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(response.body)["error"]).to eq("bad_mime")
    end
  end
end
