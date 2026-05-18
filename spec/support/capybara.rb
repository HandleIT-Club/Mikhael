# Cuprite + Capybara setup para system specs.
# Cuprite habla CDP directo con Chrome — no necesitamos Selenium ni
# chromedriver. Si no hay Chrome en el PATH, los specs system se saltan.
#
# IMPORTANTE — Rails 8 re-registra `:cuprite` cuando `driven_by :cuprite`
# se ejecuta (ver action_dispatch/system_testing/driver.rb:61), sobrescribiendo
# cualquier `Capybara.register_driver(:cuprite)` previo. Por eso pasamos las
# opciones críticas (process_timeout) vía `driven_by options:` — ahí sí las
# respeta. El ENV var FERRUM_PROCESS_TIMEOUT cubre el caso default si algún
# spec no usa `driven_by` (defense in depth).

require "capybara/rspec"
require "capybara/cuprite"

# Chrome cold-start en GitHub Actions excede los 10s del default de ferrum
# (visto: "Browser did not produce websocket url within 10 seconds"). Subimos
# el timeout y permitimos override via ENV.
CUPRITE_PROCESS_TIMEOUT = (ENV["CUPRITE_PROCESS_TIMEOUT"] || (ENV["CI"] ? "60" : "20")).to_i

Capybara.javascript_driver = :cuprite
Capybara.default_driver    = :cuprite
Capybara.default_max_wait_time = 5
Capybara.server = :puma, { Silent: true }

def cuprite_driver_options
  {
    process_timeout: CUPRITE_PROCESS_TIMEOUT,
    timeout:         CUPRITE_PROCESS_TIMEOUT,
    browser_options: { "no-sandbox" => nil, "disable-dev-shm-usage" => nil },
    inspector:       ENV["CUPRITE_INSPECTOR"] == "true",
    headless:        ENV["HEADLESS"] != "false"
  }
end

RSpec.configure do |config|
  # Rails 8 mergea internamente sobre el hash de options, así que NO lo
  # podemos freeze ni reusar entre tests — devolvemos uno nuevo cada vez.
  config.before(:each, type: :system) do
    driven_by :cuprite, screen_size: [ 1280, 800 ], options: cuprite_driver_options
  end
end
