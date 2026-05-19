require "rails_helper"

RSpec.describe Tools::Registry do
  describe ".names" do
    it "expone las 3 tools de v3.1" do
      expect(described_class.names).to contain_exactly("list_devices", "call_device", "create_reminder")
    end
  end

  describe ".openai_schema_for" do
    let(:schema) { described_class.openai_schema_for(user: nil, surface: :web) }

    it "devuelve un array de tools en formato OpenAI" do
      expect(schema).to be_an(Array)
      expect(schema.length).to eq(3)
      expect(schema.all? { |t| t[:type] == "function" }).to be true
      expect(schema.all? { |t| t[:function][:name].is_a?(String) }).to be true
    end

    it "cada tool tiene parameters como JSON schema válido" do
      schema.each do |tool|
        params = tool[:function][:parameters]
        expect(params[:type]).to eq("object")
        expect(params[:properties]).to be_a(Hash)
      end
    end

    it "list_devices no requiere parámetros" do
      list_devices = schema.find { |t| t[:function][:name] == "list_devices" }
      expect(list_devices[:function][:parameters][:required]).to eq([])
    end

    it "call_device requiere device_id" do
      call_device = schema.find { |t| t[:function][:name] == "call_device" }
      expect(call_device[:function][:parameters][:required]).to include("device_id")
    end

    it "create_reminder requiere scheduled_for y message" do
      create_reminder = schema.find { |t| t[:function][:name] == "create_reminder" }
      expect(create_reminder[:function][:parameters][:required]).to include("scheduled_for", "message")
    end
  end

  describe ".handler_for" do
    it "devuelve el handler correcto para cada tool" do
      expect(described_class.handler_for("list_devices")).to eq(Tools::Handlers::ListDevicesHandler)
      expect(described_class.handler_for("call_device")).to eq(Tools::Handlers::CallDeviceHandler)
      expect(described_class.handler_for("create_reminder")).to eq(Tools::Handlers::CreateReminderHandler)
    end

    it "raisea ArgumentError para tools desconocidas" do
      expect { described_class.handler_for("inexistente") }.to raise_error(ArgumentError, /desconocida/i)
    end
  end
end
