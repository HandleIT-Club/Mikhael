require "rails_helper"

RSpec.describe MqttPublisher do
  let(:device)  { create(:device, device_id: "esp32_riego") }
  let(:payload) { { action: "open_valve", value: 30 } }
  let(:client)  { instance_double(MQTT::Client) }

  describe ".publish" do
    it "se conecta a MQTT_URL y publica al tópico del device" do
      ENV["MQTT_URL"] = "mqtt://mikhael:secret@localhost:1883"
      expect(MQTT::Client).to receive(:connect).with("mqtt://mikhael:secret@localhost:1883").and_yield(client)
      expect(client).to receive(:publish).with("mikhael/devices/esp32_riego/command", anything, retain: false, qos: 1)
      described_class.publish(device, payload)
    end

    it "no rescata excepciones — el job decide qué reintentar" do
      allow(MQTT::Client).to receive(:connect).and_raise(Errno::ECONNREFUSED)
      expect { described_class.publish(device, payload) }.to raise_error(Errno::ECONNREFUSED)
    end

    it "ya NO tiene short-circuit cuando MQTT_URL está vacía (antes hacía return nil)" do
      ENV["MQTT_URL"] = ""
      allow(MQTT::Client).to receive(:connect).and_raise(URI::InvalidURIError)
      expect { described_class.publish(device, payload) }.to raise_error(StandardError)
    end
  end
end
