require "rails_helper"

RSpec.describe TelegramNotifierJob do
  before do
    allow(TelegramClient).to receive(:send_message)
  end

  it "manda el mensaje a Telegram en background" do
    described_class.perform_now(chat_id: "12345", text: "hola")
    expect(TelegramClient).to have_received(:send_message).with("hola", chat_id: "12345")
  end

  it "es no-op si chat_id está vacío" do
    described_class.perform_now(chat_id: "", text: "hola")
    expect(TelegramClient).not_to have_received(:send_message)
  end

  it "es no-op si text está vacío" do
    described_class.perform_now(chat_id: "12345", text: "")
    expect(TelegramClient).not_to have_received(:send_message)
  end
end
