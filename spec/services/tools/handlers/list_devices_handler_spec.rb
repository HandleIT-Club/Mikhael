require "rails_helper"

RSpec.describe Tools::Handlers::ListDevicesHandler do
  let(:user)         { create(:user) }
  let(:conversation) { user.conversations.create!(title: "t", model_id: "llama-3.3-70b-versatile", provider: "groq") }
  subject(:handler)  { described_class.new(user: user, surface: :web, conversation: conversation) }

  it "devuelve hash con devices + count cuando hay devices" do
    create(:device, name: "Riego",  device_id: "esp32_riego",  actions: %w[open_valve])
    create(:device, name: "Lampara", device_id: "esp32_lampara", actions: %w[on off])

    result = handler.call({})
    expect(result[:count]).to eq(2)
    expect(result[:devices].map { |d| d[:device_id] }).to contain_exactly("esp32_riego", "esp32_lampara")
    expect(result[:devices].first.keys).to include(:device_id, :name, :online, :actions, :security)
  end

  it "count=0 si no hay devices" do
    expect(handler.call({})).to eq(devices: [], count: 0)
  end

  it "incluye estado online/offline basado en last_seen_at" do
    fresh = create(:device, name: "Online",  device_id: "online",  last_seen_at: 30.seconds.ago,  actions: [])
    stale = create(:device, name: "Offline", device_id: "offline", last_seen_at: 10.minutes.ago, actions: [])

    result = handler.call({})
    online_entry  = result[:devices].find { |d| d[:device_id] == fresh.device_id }
    offline_entry = result[:devices].find { |d| d[:device_id] == stale.device_id }
    expect(online_entry[:online]).to be true
    expect(offline_entry[:online]).to be false
  end
end
