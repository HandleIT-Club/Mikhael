class AddMqttCredentialsToDevices < ActiveRecord::Migration[8.1]
  def change
    add_column :devices, :mqtt_username, :string
    add_column :devices, :mqtt_password_digest, :string
    add_index  :devices, :mqtt_username, unique: true, where: "mqtt_username IS NOT NULL"
  end
end
