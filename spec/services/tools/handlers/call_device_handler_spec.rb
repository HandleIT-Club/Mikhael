require "rails_helper"

RSpec.describe Tools::Handlers::CallDeviceHandler do
  let(:user)         { create(:user) }
  let(:conversation) { user.conversations.create!(title: "t", model_id: "llama-3.3-70b-versatile", provider: "groq") }
  # last_seen_at reciente → online?, condición necesaria para que el handler
  # encole el publish. Sin esto el device queda offline por default y el
  # handler corta antes (ver describe "device offline" más abajo).
  let(:device) {
    create(:device, name: "Riego", device_id: "esp32_riego",
           actions: %w[open_valve close_valve query_state],
           last_seen_at: 30.seconds.ago)
  }
  subject(:handler)  { described_class.new(user: user, surface: :web, conversation: conversation) }

  before do
    allow(MqttPublishJob).to receive(:perform_later)
  end

  describe "con action explícita (fast-path, no toca DispatchAction)" do
    it "encola MqttPublishJob con el payload directo" do
      result = handler.call({ "device_id" => device.device_id, "action" => "open_valve", "value" => 30 })

      expect(MqttPublishJob).to have_received(:perform_later).with(
        device.id,
        hash_including(action: "open_valve", value: 30)
      )
      expect(result[:queued]).to be true
      expect(result[:action]).to eq("open_valve")
      expect(result[:value]).to eq(30)
    end

    it "marca requires_confirmation cuando el device es high_security" do
      device.update!(security_level: "high")
      result = handler.call({ "device_id" => device.device_id, "action" => "open_valve" })
      expect(result[:requires_confirmation]).to be true
    end
  end

  describe "sin action explícita (delega en DispatchAction con context)" do
    it "llama a DispatchAction y encola con la action resuelta" do
      dispatch_response = { action: "open_valve", value: 60, reason: "user pidió 'abrir un minuto'", requires_confirmation: false }
      mock_dispatch = instance_double(DispatchAction)
      allow(DispatchAction).to receive(:new).and_return(mock_dispatch)
      allow(mock_dispatch).to receive(:call).and_return(Dry::Monads::Success(dispatch_response))

      result = handler.call({ "device_id" => device.device_id, "context" => "abrir un minuto" })

      expect(mock_dispatch).to have_received(:call).with(hash_including(context: "abrir un minuto", trusted: true))
      expect(MqttPublishJob).to have_received(:perform_later).with(device.id, dispatch_response)
      expect(result[:action]).to eq("open_valve")
      expect(result[:reason]).to eq("user pidió 'abrir un minuto'")
    end

    it "propaga error si DispatchAction falla" do
      mock_dispatch = instance_double(DispatchAction)
      allow(DispatchAction).to receive(:new).and_return(mock_dispatch)
      allow(mock_dispatch).to receive(:call).and_return(Dry::Monads::Failure(:all_models_exhausted))

      result = handler.call({ "device_id" => device.device_id, "context" => "abrir" })
      expect(result[:error]).to eq("all_models_exhausted")
      expect(MqttPublishJob).not_to have_received(:perform_later)
    end
  end

  it "devuelve error si el device_id no existe (defensa en profundidad, además de Policy)" do
    result = handler.call({ "device_id" => "no_existe", "action" => "x" })
    expect(result[:error]).to eq("device_not_found")
  end

  # Bug visto en producción: device offline, el AI dijo "iniciaste el riego"
  # porque el handler reportaba queued: true aunque Mosquitto sin retained
  # mandaba el publish al vacío. Ahora cortamos antes y avisamos honesto.
  describe "device offline (last_seen_at viejo o nunca conectó)" do
    let(:offline_device) {
      create(:device, name: "Riego", device_id: "esp32_riego_off",
             actions: %w[open_valve], last_seen_at: nil)
    }

    it "NO encola el MqttPublishJob — no hay quien lo reciba" do
      handler.call({ "device_id" => offline_device.device_id, "action" => "open_valve" })
      expect(MqttPublishJob).not_to have_received(:perform_later)
    end

    it "devuelve observation con online:false + mensaje para que el AI replique honesto" do
      result = handler.call({ "device_id" => offline_device.device_id, "action" => "open_valve" })
      expect(result[:online]).to be false
      expect(result[:queued]).to be false
      expect(result[:error]).to eq("device_offline")
      expect(result[:message]).to match(/nunca se conectó/i)
      expect(result[:message]).to match(/NO se envió el comando/i)
    end

    it "para device que estuvo online hace rato, el mensaje incluye cuánto tiempo" do
      stale = create(:device, name: "Stale", device_id: "stale_d", actions: %w[on],
                     last_seen_at: 30.minutes.ago)
      result = handler.call({ "device_id" => stale.device_id, "action" => "on" })
      expect(result[:message]).to match(/última vez conectado/i)
    end
  end
end
