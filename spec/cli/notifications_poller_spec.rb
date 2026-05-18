require "rails_helper"
require "webmock/rspec"
require Rails.root.join("lib/cli/notifications_poller")

RSpec.describe Cli::NotificationsPoller do
  let(:url)   { "http://example.test" }
  let(:token) { "test-token-123" }

  def stub_notifications(notifications, since: nil)
    query = since ? { since: since.to_s } : {}
    stub_request(:get, "#{url}/api/v1/notifications").with(query: query)
      .to_return(
        status:  200,
        body:    { notifications: notifications, count: notifications.size }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
  end

  describe "#poll_once" do
    it "llama al endpoint con Bearer token y devuelve las notifications" do
      stub_notifications([ { "id" => 1, "kind" => "reminder_notify", "payload" => { "text" => "hola" } } ])

      poller = described_class.new(url: url, api_token: token)
      result = poller.poll_once

      expect(result.size).to eq(1)
      expect(result.first["kind"]).to eq("reminder_notify")
      expect(WebMock).to have_requested(:get, "#{url}/api/v1/notifications")
        .with(headers: { "Authorization" => "Bearer #{token}" })
    end

    it "incluye since en query param después del primer poll" do
      stub_notifications([ { "id" => 42, "kind" => "x", "payload" => {} } ])
      stub_notifications([], since: 42)

      poller = described_class.new(url: url, api_token: token)
      poller.poll_once
      poller.poll_once

      expect(WebMock).to have_requested(:get, "#{url}/api/v1/notifications").with(query: { since: "42" })
    end

    it "invoca el callback on_notification con cada notif recibida" do
      stub_notifications([
        { "id" => 1, "kind" => "a", "payload" => { "text" => "uno" } },
        { "id" => 2, "kind" => "b", "payload" => { "text" => "dos" } }
      ])
      received = []
      poller = described_class.new(url: url, api_token: token, on_notification: ->(n) { received << n["payload"]["text"] })

      poller.poll_once
      expect(received).to eq(%w[uno dos])
    end

    it "no falla si el server devuelve error (red caída, timeout, etc.)" do
      stub_request(:get, "#{url}/api/v1/notifications").to_raise(Errno::ECONNREFUSED)
      poller = described_class.new(url: url, api_token: token)
      expect { poller.poll_once }.not_to raise_error
      expect(poller.poll_once).to eq([])
    end
  end

  describe "#start / #stop" do
    it "no arranca si el token está vacío" do
      poller = described_class.new(url: url, api_token: "")
      poller.start
      expect(poller).not_to be_running
    end
  end
end
