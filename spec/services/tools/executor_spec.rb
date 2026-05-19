require "rails_helper"

# Executor es el "controlador" de un tool_call: parsea args, policy, handler,
# audit log. Estos specs validan el pipeline + casos de error.
RSpec.describe Tools::Executor do
  let(:user)         { create(:user) }
  let(:conversation) { user.conversations.create!(title: "t", model_id: "llama-3.3-70b-versatile", provider: "groq") }

  def tool_call(name:, args: {}, id: "call_#{SecureRandom.hex(4)}")
    { "id" => id, "type" => "function", "function" => { "name" => name, "arguments" => args.to_json } }
  end

  describe "happy path" do
    it "ejecuta list_devices y crea un ToolCallLog con result" do
      create(:device, device_id: "x", actions: %w[on off])

      expect {
        result = described_class.call(tool_call(name: "list_devices"),
                                      user: user, surface: :web, conversation: conversation)
        expect(result[:tool_call_id]).to start_with("call_")
        expect(result[:result][:count]).to eq(1)
      }.to change(ToolCallLog, :count).by(1)

      log = ToolCallLog.last
      expect(log.tool_name).to eq("list_devices")
      expect(log.args).to eq({})
      expect(log.result).to include("count" => 1)
      expect(log.error).to be_nil
      expect(log.latency_ms).to be >= 0
    end
  end

  describe "Policy::Unauthorized" do
    it "registra el log con error y devuelve tool_call_id + error" do
      expect {
        result = described_class.call(
          tool_call(name: "call_device", args: { "device_id" => "no_existe" }),
          user: user, surface: :web, conversation: conversation
        )
        expect(result[:error]).to match(/unauthorized.*device_not_found/)
      }.to change(ToolCallLog, :count).by(1)

      log = ToolCallLog.last
      expect(log.error).to match(/Unauthorized.*device_not_found/)
      expect(log.result).to be_nil
    end
  end

  describe "tool desconocida (LLM inventó nombre)" do
    it "devuelve error sin crashear" do
      result = described_class.call(
        tool_call(name: "rm_rf"),
        user: user, surface: :web, conversation: conversation
      )
      expect(result[:error]).to match(/unauthorized.*unknown_tool/)
    end
  end

  describe "arguments malformados" do
    it "no crashea, guarda el raw en args con _parse_error flag" do
      bad_call = {
        "id" => "call_x", "type" => "function",
        "function" => { "name" => "list_devices", "arguments" => "{not_valid_json" }
      }

      expect {
        described_class.call(bad_call, user: user, surface: :web, conversation: conversation)
      }.to change(ToolCallLog, :count).by(1)

      log = ToolCallLog.last
      expect(log.args).to include("_parse_error" => true)
    end
  end

  describe "handler crash (StandardError no Policy)" do
    it "captura, registra en log con error, no propaga" do
      allow_any_instance_of(Tools::Handlers::ListDevicesHandler).to receive(:call).and_raise(RuntimeError, "boom")

      expect {
        result = described_class.call(tool_call(name: "list_devices"),
                                      user: user, surface: :web, conversation: conversation)
        expect(result[:error]).to match(/execution_failed.*boom/)
      }.to change(ToolCallLog, :count).by(1)

      log = ToolCallLog.last
      expect(log.error).to match(/RuntimeError.*boom/)
    end
  end
end
