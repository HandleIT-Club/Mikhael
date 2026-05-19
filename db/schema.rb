# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_05_18_161927) do
  create_table "conversations", force: :cascade do |t|
    t.datetime "context_cutoff_at"
    t.datetime "created_at", null: false
    t.boolean "hidden", default: false, null: false
    t.string "model_id"
    t.string "provider"
    t.string "system_prompt_fingerprint"
    t.string "title"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["user_id"], name: "index_conversations_on_user_id"
  end

  create_table "devices", force: :cascade do |t|
    t.text "actions"
    t.datetime "created_at", null: false
    t.string "device_id", null: false
    t.datetime "last_seen_at"
    t.string "mqtt_password_digest"
    t.string "mqtt_username"
    t.string "name", null: false
    t.string "security_level", default: "normal", null: false
    t.text "system_prompt", default: "", null: false
    t.string "token", null: false
    t.datetime "updated_at", null: false
    t.index ["device_id"], name: "index_devices_on_device_id", unique: true
    t.index ["mqtt_username"], name: "index_devices_on_mqtt_username", unique: true, where: "mqtt_username IS NOT NULL"
    t.index ["token"], name: "index_devices_on_token", unique: true
  end

  create_table "idempotency_records", force: :cascade do |t|
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.string "key", null: false
    t.integer "owner_id", null: false
    t.string "owner_type", null: false
    t.string "request_hash", null: false
    t.text "response_body"
    t.integer "response_status"
    t.datetime "updated_at", null: false
    t.index ["completed_at"], name: "index_idempotency_records_on_completed_at"
    t.index ["owner_type", "owner_id", "key"], name: "index_idempotency_records_on_owner_and_key", unique: true
    t.index ["owner_type", "owner_id"], name: "index_idempotency_records_on_owner"
  end

  create_table "memories", force: :cascade do |t|
    t.integer "conversation_id"
    t.datetime "created_at", null: false
    t.string "keywords", null: false
    t.text "summary", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["conversation_id"], name: "index_memories_on_conversation_id"
    t.index ["user_id"], name: "index_memories_on_user_id"
  end

  create_table "messages", force: :cascade do |t|
    t.text "content"
    t.integer "conversation_id", null: false
    t.datetime "created_at", null: false
    t.string "model_id"
    t.string "provider"
    t.string "role"
    t.string "tool_call_id"
    t.text "tool_calls"
    t.datetime "updated_at", null: false
    t.index ["conversation_id", "created_at"], name: "index_messages_on_conversation_id_and_created_at"
    t.index ["conversation_id"], name: "index_messages_on_conversation_id"
    t.index ["tool_call_id"], name: "index_messages_on_tool_call_id"
  end

  create_table "notifications", force: :cascade do |t|
    t.datetime "cli_delivered_at"
    t.datetime "created_at", null: false
    t.string "kind", null: false
    t.text "payload", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["created_at"], name: "index_notifications_on_created_at"
    t.index ["user_id", "cli_delivered_at"], name: "index_notifications_on_user_id_and_cli_delivered_at"
    t.index ["user_id"], name: "index_notifications_on_user_id"
  end

  create_table "pending_admin_notifications", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "delivered_at"
    t.integer "device_id"
    t.text "payload", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_pending_admin_notifications_on_created_at"
    t.index ["delivered_at"], name: "index_pending_admin_notifications_on_delivered_at"
    t.index ["device_id"], name: "index_pending_admin_notifications_on_device_id"
  end

  create_table "reminders", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "device_id"
    t.datetime "executed_at"
    t.string "kind", default: "notify", null: false
    t.text "message", null: false
    t.datetime "scheduled_for", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["device_id"], name: "index_reminders_on_device_id"
    t.index ["executed_at"], name: "index_reminders_on_executed_at"
    t.index ["scheduled_for"], name: "index_reminders_on_scheduled_for"
    t.index ["user_id"], name: "index_reminders_on_user_id"
  end

  create_table "settings", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "key", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.text "value"
    t.index ["user_id", "key"], name: "index_settings_on_user_id_and_key", unique: true
    t.index ["user_id"], name: "index_settings_on_user_id"
  end

  create_table "tool_call_logs", force: :cascade do |t|
    t.text "args", null: false
    t.integer "conversation_id"
    t.datetime "created_at", null: false
    t.text "error"
    t.integer "latency_ms", default: 0, null: false
    t.text "result"
    t.string "tool_name", null: false
    t.integer "user_id", null: false
    t.index ["conversation_id"], name: "index_tool_call_logs_on_conversation_id"
    t.index ["created_at"], name: "index_tool_call_logs_on_created_at"
    t.index ["tool_name"], name: "index_tool_call_logs_on_tool_name"
    t.index ["user_id"], name: "index_tool_call_logs_on_user_id"
  end

  create_table "users", force: :cascade do |t|
    t.boolean "admin", default: false, null: false
    t.string "api_token_digest", null: false
    t.datetime "created_at", null: false
    t.string "email", null: false
    t.string "password_digest", null: false
    t.string "telegram_chat_id"
    t.datetime "updated_at", null: false
    t.index ["api_token_digest"], name: "index_users_on_api_token_digest", unique: true
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["telegram_chat_id"], name: "index_users_on_telegram_chat_id", unique: true
  end

  add_foreign_key "conversations", "users"
  add_foreign_key "memories", "conversations"
  add_foreign_key "memories", "users"
  add_foreign_key "messages", "conversations"
  add_foreign_key "notifications", "users"
  add_foreign_key "pending_admin_notifications", "devices", on_delete: :nullify
  add_foreign_key "reminders", "devices", on_delete: :nullify
  add_foreign_key "reminders", "users"
  add_foreign_key "settings", "users"
  add_foreign_key "tool_call_logs", "conversations"
  add_foreign_key "tool_call_logs", "users"
end
