require "rails_helper"

RSpec.describe Tools::Policy do
  let(:user) { create(:user) }

  describe ".authorize! (general)" do
    it "raisea si user es nil" do
      expect { described_class.authorize!(user: nil, tool_name: "list_devices", args: {}) }
        .to raise_error(Tools::Policy::Unauthorized, /user_required/)
    end

    it "raisea para una tool desconocida (defensa contra LLM inventando nombres)" do
      expect { described_class.authorize!(user: user, tool_name: "rm_rf", args: {}) }
        .to raise_error(Tools::Policy::Unauthorized, /unknown_tool/)
    end
  end

  describe "list_devices" do
    it "permite a cualquier user autenticado" do
      expect { described_class.authorize!(user: user, tool_name: "list_devices", args: {}) }.not_to raise_error
    end
  end

  describe "create_reminder" do
    it "permite con scheduled_for y message presentes" do
      expect {
        described_class.authorize!(user: user, tool_name: "create_reminder",
                                   args: { "scheduled_for" => "2026-06-01T10:00:00Z", "message" => "comer" })
      }.not_to raise_error
    end

    it "raisea cuando no hay ni when ni message significativo (defensa contra tool_calls vacíos)" do
      expect {
        described_class.authorize!(user: user, tool_name: "create_reminder", args: { "message" => "" })
      }.to raise_error(Tools::Policy::Unauthorized, /missing_data/)
    end
  end

  describe "call_device" do
    let!(:device) {
      create(:device, name: "Riego", device_id: "esp32_riego",
             actions: %w[open_valve close_valve query_state])
    }

    it "permite cuando la action está en actions_list" do
      expect {
        described_class.authorize!(user: user, tool_name: "call_device",
                                   args: { "device_id" => "esp32_riego", "action" => "open_valve" })
      }.not_to raise_error
    end

    it "raisea cuando la action NO está en actions_list (whitelist)" do
      expect {
        described_class.authorize!(user: user, tool_name: "call_device",
                                   args: { "device_id" => "esp32_riego", "action" => "format_disk" })
      }.to raise_error(Tools::Policy::Unauthorized, /action_not_whitelisted/)
    end

    it "raisea cuando el device no existe" do
      expect {
        described_class.authorize!(user: user, tool_name: "call_device",
                                   args: { "device_id" => "no_existe", "action" => "x" })
      }.to raise_error(Tools::Policy::Unauthorized, /device_not_found/)
    end

    it "raisea cuando falta device_id" do
      expect {
        described_class.authorize!(user: user, tool_name: "call_device", args: { "action" => "x" })
      }.to raise_error(Tools::Policy::Unauthorized, /device_id_required/)
    end

    it "permite sin action explícita (delegará en DispatchAction)" do
      # Sin action específica el LLM espera que DispatchAction resuelva.
      # Policy no puede validar contra actions_list porque no sabe aún qué se ejecutará.
      expect {
        described_class.authorize!(user: user, tool_name: "call_device",
                                   args: { "device_id" => "esp32_riego" })
      }.not_to raise_error
    end
  end
end
