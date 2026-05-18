require "spec_helper"
ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
abort("The Rails environment is running in production mode!") if Rails.env.production?
require "rspec/rails"

Rails.root.glob("spec/support/**/*.rb").sort_by(&:to_s).each { |f| require f }

begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end

RSpec.configure do |config|
  config.use_transactional_fixtures = true
  config.infer_spec_type_from_file_location!
  config.filter_rails_from_backtrace!

  config.include FactoryBot::Syntax::Methods
  config.include ActiveSupport::Testing::TimeHelpers
  config.include ActiveJob::TestHelper

  # Limpiamos el store de rate limiting entre tests para que los contadores
  # de un test no afecten al siguiente. Rails.cache también se limpia porque
  # algunos jobs (NotifyAdminsJob, TelegramPollJob) usan advisory locks ahí
  # y si un test los deja seteados, los siguientes specs no entran al lock.
  config.before do
    RATE_LIMIT_STORE.clear
    Rails.cache.clear
  end

  # Reset Current.user entre tests para que el state thread-local no se
  # filtre. CurrentAttributes hace esto automáticamente entre requests
  # vía middleware, pero entre specs (que no son requests) hay que limpiarlo.
  config.before { Current.reset }
end

Shoulda::Matchers.configure do |config|
  config.integrate do |with|
    with.test_framework :rspec
    with.library :rails
  end
end
