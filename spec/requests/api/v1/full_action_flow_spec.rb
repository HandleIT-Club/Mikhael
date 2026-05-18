require "rails_helper"

# Spec end-to-end de los dos flows que faltaban en la suite:
#
# A) DEVICE → mikhael (el ESP32 pregunta qué hacer):
#      ESP32 → POST /api/v1/action (Bearer device.token)
#            → DispatchAction (AI elige action JSON)
#            → response al device (que ejecuta solo)
#            → PendingAdminNotification persistida
#            → NotifyAdminsJob (debounce 30s) → TelegramClient batched
#
# B) USER → mikhael → device (el admin manda un comando desde la web):
#      User admin → POST /api/v1/devices/:id/command (Bearer api_token)
#                 → DispatchAction (AI elige action JSON)
#                 → MqttPublishJob → MqttPublisher → broker → ESP32
#
# Los specs unitarios cubren cada capa por separado; este E2E protege contra
# regresiones en las transiciones (un controller que olvida encolar un job,
# un job que pasa keys mal, un cambio de header que rompe la auth).
RSpec.describe "Flujo end-to-end API ↔ device ↔ admin", type: :request do
  let(:device)      { create(:device, device_id: "esp32_riego", name: "Riego") }
  let(:admin)       { create(:user, :admin, :with_telegram) }
  let(:mock_ai)     { instance_double(Ai::RubyLlmClient) }
  let(:mqtt_client) { instance_double(MQTT::Client) }
  let(:ai_response) do
    AiResponse.new(
      content:  '{"action":"open_valve","value":30,"reason":"humedad 20%"}',
      model:    "llama-3.3-70b-versatile",
      provider: "groq"
    )
  end

  before do
    admin
    stub_ai_provider!
    allow(OllamaModels).to receive(:installed).and_return([])
    allow(Ai::Dispatcher).to receive(:for).and_return(mock_ai)
    allow(mock_ai).to receive(:chat).and_return(Dry::Monads::Success(ai_response))
    allow(MQTT::Client).to receive(:connect).and_yield(mqtt_client)
    allow(mqtt_client).to receive(:publish)
    allow(TelegramClient).to receive(:send_message)
    ENV["MQTT_URL"] = "mqtt://mikhael:secret@localhost:1883"
  end

  # ─────────────────────────────────────────────────────────────────────────
  describe "Flow A — ESP32 pregunta vía POST /api/v1/action" do
    let(:headers) do
      {
        "Content-Type"  => "application/json",
        "Accept"        => "application/json",
        "Authorization" => "Bearer #{device.token}"
      }
    end

    it "responde 200 al device con la acción estructurada" do
      post "/api/v1/action", params: { context: "humedad: 20%" }.to_json, headers: headers
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to include("action" => "open_valve", "value" => 30)
    end

    it "persiste una PendingAdminNotification y encola NotifyAdminsJob con wait 30s" do
      expect {
        post "/api/v1/action", params: { context: "humedad: 20%" }.to_json, headers: headers
      }.to change(PendingAdminNotification, :count).by(1)
        .and have_enqueued_job(NotifyAdminsJob).at(be_within(2.seconds).of(30.seconds.from_now))

      pn = PendingAdminNotification.last
      expect(pn.payload).to include("action" => "open_valve", "device_name" => "Riego")
    end

    it "al ejecutarse NotifyAdminsJob, manda UN mensaje agrupado al admin (no N por device)" do
      3.times do |i|
        post "/api/v1/action",
             params: { context: "humedad #{i}%" }.to_json,
             headers: headers.merge("Idempotency-Key" => "key-#{i}")
      end
      expect(PendingAdminNotification.undelivered.count).to eq(3)

      NotifyAdminsJob.perform_now

      expect(TelegramClient).to have_received(:send_message).once
      expect(TelegramClient).to have_received(:send_message)
        .with(/3 acciones de devices/, chat_id: admin.telegram_chat_id)
      expect(PendingAdminNotification.undelivered.count).to eq(0)
    end

    it "Idempotency-Key evita doble ejecución del flow ante reintentos del device" do
      idem = headers.merge("Idempotency-Key" => "device-cmd-flow-1")

      post "/api/v1/action", params: { context: "humedad: 20%" }.to_json, headers: idem
      first_body = response.body

      post "/api/v1/action", params: { context: "humedad: 20%" }.to_json, headers: idem

      expect(response.body).to eq(first_body)
      expect(mock_ai).to have_received(:chat).once
      expect(PendingAdminNotification.count).to eq(1)
    end
  end

  # ─────────────────────────────────────────────────────────────────────────
  describe "Flow B — admin manda comando vía POST /api/v1/devices/:id/command" do
    let(:headers) do
      {
        "Content-Type"  => "application/json",
        "Accept"        => "application/json",
        "Authorization" => "Bearer #{admin.api_token}"
      }
    end

    it "responde 200 y encola MqttPublishJob con el device.id y payload" do
      expect {
        post "/api/v1/devices/#{device.id}/command",
             params:  { message: "abrí el riego" }.to_json,
             headers: headers
      }.to have_enqueued_job(MqttPublishJob).with(device.id, hash_including(action: "open_valve"))

      expect(response).to have_http_status(:ok)
    end

    it "al ejecutarse MqttPublishJob, publica al tópico correcto del broker" do
      perform_enqueued_jobs(only: MqttPublishJob) do
        post "/api/v1/devices/#{device.id}/command",
             params:  { message: "abrí el riego" }.to_json,
             headers: headers
      end

      expect(MQTT::Client).to have_received(:connect).with("mqtt://mikhael:secret@localhost:1883")
      expect(mqtt_client).to have_received(:publish).with(
        "mikhael/devices/esp32_riego/command",
        a_string_including('"action":"open_valve"', '"value":30'),
        retain: false,
        qos: 1
      )
    end

    it "MqttPublishJob reintenta cuando el broker rechaza la conexión" do
      first_try = true
      allow(MqttPublisher).to receive(:publish) do |_dev, _payload|
        if first_try
          first_try = false
          raise Errno::ECONNREFUSED
        end
      end

      perform_enqueued_jobs(only: MqttPublishJob) do
        post "/api/v1/devices/#{device.id}/command",
             params:  { message: "abrí el riego" }.to_json,
             headers: headers
      end

      expect(MqttPublisher).to have_received(:publish).at_least(:twice)
    end
  end
end
