class CreateNotifications < ActiveRecord::Migration[8.1]
  def change
    create_table :notifications do |t|
      t.references :user, null: false, foreign_key: true
      t.string :kind, null: false
      t.text :payload, null: false
      # Marca cuándo el CLI consumió la notif via polling endpoint.
      # Telegram tiene su propio flow (TelegramClient.send_message) y NO
      # marca este campo — es exclusivo del CLI.
      t.datetime :cli_delivered_at
      t.timestamps
    end

    add_index :notifications, [ :user_id, :cli_delivered_at ]
    add_index :notifications, :created_at
  end
end
