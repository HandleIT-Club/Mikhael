require "rails_helper"

RSpec.describe Device, type: :model do
  subject(:device) { build(:device) }

  describe "validations" do
    it { is_expected.to validate_presence_of(:device_id) }
    it { is_expected.to validate_presence_of(:name) }
    it { is_expected.to validate_presence_of(:system_prompt) }
    it "no permite device_id duplicados" do
      existing = create(:device)
      duplicate = build(:device, device_id: existing.device_id)
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:device_id]).to be_present
    end
    it { is_expected.to validate_inclusion_of(:security_level).in_array(%w[normal high]) }

    it "es válido con atributos correctos" do
      expect(device).to be_valid
    end
  end

  describe "token" do
    it "genera un token al crear" do
      device.save!
      expect(device.token).to be_present
      expect(device.token.length).to eq(64)
    end

    it "los tokens son únicos entre dispositivos" do
      d1 = create(:device)
      d2 = create(:device)
      expect(d1.token).not_to eq(d2.token)
    end

    it "no sobreescribe un token existente" do
      device.token = "tok_existente"
      device.save!
      expect(device.token).to eq("tok_existente")
    end
  end

  describe "#high_security?" do
    it "devuelve true cuando security_level es high" do
      expect(build(:device, :high_security)).to be_high_security
    end

    it "devuelve false cuando security_level es normal" do
      expect(build(:device)).not_to be_high_security
    end
  end

  describe "#online?" do
    it "devuelve true si last_seen_at es reciente" do
      device = build(:device, last_seen_at: 1.minute.ago)
      expect(device).to be_online
    end

    it "devuelve false si last_seen_at supera el umbral" do
      device = build(:device, last_seen_at: 10.minutes.ago)
      expect(device).not_to be_online
    end

    it "devuelve false si nunca reportó" do
      device = build(:device, last_seen_at: nil)
      expect(device).not_to be_online
    end
  end

  describe "#touch_last_seen!" do
    it "actualiza last_seen_at a Time.current" do
      device = create(:device)
      expect { device.touch_last_seen! }.to change { device.reload.last_seen_at }
      expect(device.last_seen_at).to be_within(2.seconds).of(Time.current)
    end
  end

  describe "credenciales MQTT per-device (auth nivel 2)" do
    it "genera mqtt_username y mqtt_password_plain al crear" do
      device = create(:device, device_id: "esp32_riego")
      expect(device.mqtt_username).to be_present
      expect(device.mqtt_username).to start_with("device_")
      expect(device.mqtt_password_plain).to be_present
      expect(device.mqtt_password_plain.length).to be >= 20
      expect(device.mqtt_password_digest).to be_present
    end

    it "no expone el plain en la DB — solo el digest" do
      device = create(:device)
      reloaded = Device.find(device.id)
      expect(reloaded.mqtt_password_plain).to be_nil # plain solo vive en memoria
      expect(reloaded.mqtt_password_digest).to be_present
    end

    it "verifica password con authenticate_mqtt_password (has_secure_password)" do
      device = create(:device)
      plain  = device.mqtt_password_plain
      expect(device.authenticate_mqtt_password(plain)).to be_truthy
      expect(device.authenticate_mqtt_password("wrong")).to be(false)
    end

    it "regenerate_mqtt_password! rota la credencial y devuelve nuevo plain" do
      device = create(:device)
      old_digest = device.mqtt_password_digest
      new_plain = device.regenerate_mqtt_password!
      expect(new_plain).to be_present
      expect(device.reload.mqtt_password_digest).not_to eq(old_digest)
      expect(device.authenticate_mqtt_password(new_plain)).to be_truthy
    end

    it "tópicos MQTT son derivados de device_id" do
      device = create(:device, device_id: "esp32_riego")
      expect(device.mqtt_command_topic).to eq("mikhael/devices/esp32_riego/command")
      expect(device.mqtt_state_topic).to eq("mikhael/devices/esp32_riego/state")
    end
  end
end
