require "rails_helper"

RSpec.describe "Api::V1::Notifications", type: :request do
  let(:user)    { create(:user) }
  let(:headers) { { "Authorization" => "Bearer #{user.api_token}", "Accept" => "application/json" } }

  describe "GET /api/v1/notifications" do
    it "devuelve las pending del current_user con count" do
      n1 = create(:notification, user: user)
      n2 = create(:notification, user: user)
      _foreign = create(:notification, user: create(:user))

      get "/api/v1/notifications", headers: headers

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body["count"]).to eq(2)
      ids = body["notifications"].map { |n| n["id"] }
      expect(ids).to contain_exactly(n1.id, n2.id)
    end

    it "marca cli_delivered_at al servir (segundo poll devuelve [])" do
      create(:notification, user: user)
      get "/api/v1/notifications", headers: headers
      expect(JSON.parse(response.body)["count"]).to eq(1)

      get "/api/v1/notifications", headers: headers
      expect(JSON.parse(response.body)["count"]).to eq(0)
    end

    it "respeta el parámetro since (paginación incremental)" do
      n1 = create(:notification, user: user)
      n2 = create(:notification, user: user)
      get "/api/v1/notifications", params: { since: n1.id }, headers: headers
      body = JSON.parse(response.body)
      expect(body["notifications"].map { |n| n["id"] }).to eq([ n2.id ])
    end

    it "incluye payload completo en la respuesta" do
      create(:notification, user: user, kind: "reminder_notify",
                            payload: { "message" => "x", "text" => "⏰ x", "reminder_id" => 42 })
      get "/api/v1/notifications", headers: headers
      first = JSON.parse(response.body)["notifications"].first
      expect(first["kind"]).to eq("reminder_notify")
      expect(first["payload"]).to include("message" => "x", "text" => "⏰ x", "reminder_id" => 42)
    end

    it "rechaza sin Bearer token" do
      get "/api/v1/notifications"
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
