FactoryBot.define do
  factory :idempotency_record do
    association :owner, factory: :user
    sequence(:key) { |n| "key-#{n}" }
    request_hash   { Digest::SHA256.hexdigest("body") }
    response_status { 200 }
    response_body   { { ok: true }.to_json }
    completed_at    { Time.current }
  end
end
