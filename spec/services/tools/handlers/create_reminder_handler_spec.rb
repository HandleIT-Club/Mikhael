require "rails_helper"

RSpec.describe Tools::Handlers::CreateReminderHandler do
  let(:user)         { create(:user) }
  let(:conversation) { user.conversations.create!(title: "t", model_id: "llama-3.3-70b-versatile", provider: "groq") }
  subject(:handler)  { described_class.new(user: user, surface: :web, conversation: conversation) }

  before do
    allow(ExecuteReminderJob).to receive(:set).and_return(ExecuteReminderJob)
    allow(ExecuteReminderJob).to receive(:perform_later)
  end

  describe "con ISO8601 válido" do
    it "crea el Reminder y encola ExecuteReminderJob" do
      future = 10.minutes.from_now.utc.iso8601

      expect {
        result = handler.call({ "scheduled_for" => future, "message" => "comer", "kind" => "notify" })
        expect(result[:reminder_id]).to be_a(Integer)
        expect(result[:message]).to eq("comer")
      }.to change(Reminder, :count).by(1)

      expect(ExecuteReminderJob).to have_received(:perform_later)
    end
  end

  describe "con ISO8601 inválido o pasado" do
    it "intenta fallback parseando relative time del message" do
      result = handler.call({ "scheduled_for" => "YYYY-MM-DD", "message" => "en 15 minutos comer algo" })
      expect(result[:reminder_id]).to be_a(Integer)
      reminder = Reminder.last
      expect(reminder.scheduled_for).to be_within(5.seconds).of(15.minutes.from_now)
    end

    it "devuelve error si no puede parsear ni absoluto ni relativo" do
      result = handler.call({ "scheduled_for" => "blah", "message" => "X" })
      expect(result[:error]).to eq("time_unreadable")
      expect(Reminder.count).to eq(0)
    end

    it "devuelve error si la fecha quedó en el pasado y no hay relative válido" do
      result = handler.call({ "scheduled_for" => 1.hour.ago.utc.iso8601, "message" => "sin tiempo" })
      expect(result[:error]).to eq("time_unreadable").or eq("time_in_past")
    end
  end

  describe "con kind=query_device y device_id existente" do
    let!(:device) { create(:device, device_id: "esp32_riego", actions: %w[query_state]) }

    it "asocia el device al reminder" do
      future = 30.minutes.from_now.utc.iso8601
      result = handler.call({ "scheduled_for" => future, "message" => "chequear", "kind" => "query_device", "device_id" => "esp32_riego" })
      expect(result[:reminder_id]).to be_a(Integer)
      reminder = Reminder.last
      expect(reminder.device_id).to eq(device.id)
      expect(reminder.kind).to eq("query_device")
    end
  end

  describe "dedup" do
    it "detecta duplicado dentro de la ventana corta y NO crea otro" do
      future = 5.minutes.from_now.utc.iso8601
      first  = handler.call({ "scheduled_for" => future, "message" => "regar" })
      second = handler.call({ "scheduled_for" => future, "message" => "regar" })

      expect(Reminder.count).to eq(1)
      expect(second[:dedup]).to be true
      expect(second[:reminder_id]).to eq(first[:reminder_id])
    end
  end
end
