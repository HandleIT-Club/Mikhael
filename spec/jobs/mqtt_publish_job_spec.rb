require "rails_helper"

RSpec.describe MqttPublishJob do
  let(:device)  { create(:device) }
  let(:payload) { { action: "open_valve", value: 30, reason: "humedad baja" } }

  before do
    allow(MqttPublisher).to receive(:publish)
  end

  describe "#perform" do
    it "delega en MqttPublisher.publish con el device y payload con symbol keys" do
      described_class.perform_now(device.id, payload)
      expect(MqttPublisher).to have_received(:publish).with(device, hash_including(action: "open_valve"))
    end

    it "re-simboliza las keys cuando Active Job las serializa a strings" do
      # Simula lo que pasa después de la serialización JSON del job
      string_payload = payload.deep_stringify_keys
      described_class.perform_now(device.id, string_payload)
      expect(MqttPublisher).to have_received(:publish).with(device, hash_including(action: "open_valve"))
    end

    it "no crashea si el device fue borrado entre encolar y ejecutar" do
      device_id = device.id
      device.destroy
      expect { described_class.perform_now(device_id, payload) }.not_to raise_error
      expect(MqttPublisher).not_to have_received(:publish)
    end
  end

  describe "retries (entrega garantizada)" do
    it "reintenta en ECONNREFUSED (Mosquitto caído)" do
      first_call = true
      allow(MqttPublisher).to receive(:publish) do |_dev, _payload|
        if first_call
          first_call = false
          raise Errno::ECONNREFUSED
        end
        nil
      end

      perform_enqueued_jobs do
        described_class.perform_later(device.id, payload)
      end

      expect(MqttPublisher).to have_received(:publish).twice
    end

    it "reintenta en MQTT::Exception" do
      first_call = true
      allow(MqttPublisher).to receive(:publish) do |_dev, _payload|
        if first_call
          first_call = false
          raise MQTT::Exception, "broker timeout"
        end
        nil
      end

      perform_enqueued_jobs do
        described_class.perform_later(device.id, payload)
      end

      expect(MqttPublisher).to have_received(:publish).twice
    end
  end

  describe "wiring desde los callers" do
    let(:test_user) { create(:user) }
    let(:mock_client) { instance_double(Ai::RubyLlmClient) }

    before do
      stub_ai_provider!
      allow(OllamaModels).to receive(:installed).and_return([])
      allow(Ai::Dispatcher).to receive(:for).and_return(mock_client)
      allow(mock_client).to receive(:chat).and_return(
        Dry::Monads::Success(AiResponse.new(content: '{"action":"open_valve","value":1,"reason":"x"}', model: "m", provider: "p"))
      )
    end

    it "ToolCallExecutor encola el job en vez de publicar sync" do
      device_named = create(:device, device_id: "esp32_riego", name: "Riego")

      expect {
        ToolCallExecutor.new(user_message: "abrí el riego", user: test_user)
                        .call(%({"tool":"call_device","device_id":"esp32_riego","context":"x"}))
      }.to have_enqueued_job(described_class).with(device_named.id, hash_including(action: "open_valve"))
    end
  end
end
