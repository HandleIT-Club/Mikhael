FactoryBot.define do
  factory :notification do
    user
    kind     { "reminder_notify" }
    payload  { { "message" => "comprar leche", "text" => "⏰ Recordatorio: comprar leche" } }
  end
end
