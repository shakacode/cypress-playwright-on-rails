#!/usr/bin/env bash
set -eo pipefail

echo '--- testing rails 8'

echo '-- setting environment'
export DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
export RAILS_ENV=test
export BUNDLE_GEMFILE="$DIR/Gemfile"
cd $DIR

echo '-- bundle install'
bundle --version
bundle config set --local path 'vendor/bundle'
bundle install --quiet --gemfile="$DIR/Gemfile" --retry 2

echo '-- migration'
bundle exec ./bin/rails db:drop || true
bundle exec ./bin/rails db:create db:migrate

echo '-- cypress install'
bundle exec ./bin/rails g cypress_on_rails:install --install_folder=test --framework cypress --install_with=npm --force

echo '-- cypress_on_rails:doctor (fresh default install)'
bundle exec ./bin/rails cypress_on_rails:doctor -- --json | ruby -rjson -e '
  report = JSON.parse($stdin.read)
  checks = report.fetch("checks").to_h { |check| [check["id"], check] }
  statuses = checks.transform_values { |check| check["status"] }
  other_statuses = statuses.reject { |id, _| %w[vcr transactional_puma].include?(id) }.values
  max_threads = checks.dig("transactional_puma", "details", "max_threads")
  unless report["ok"] && statuses["vcr"] == "warn" && statuses["transactional_puma"] == "warn" &&
         max_threads == 3 && other_statuses.size == 5 && other_statuses.all?("ok")
    abort("Expected fresh-install warnings (vcr, transactional_puma max_threads=3) with exit 0, got: #{statuses.inspect} max_threads=#{max_threads.inspect}")
  end
'

echo '-- cypress_on_rails:doctor (ENV[CYPRESS]-gated VCR middleware)'
cp config/initializers/cypress_on_rails.rb config/initializers/cypress_on_rails.rb.bak
cat <<'RUBY' >> config/initializers/cypress_on_rails.rb
CypressOnRails.configure do |c|
  c.use_vcr_middleware = !Rails.env.production? && ENV['CYPRESS'].present?
end
RUBY
vcr_status=0
RAILS_MAX_THREADS=1 bundle exec ./bin/rails cypress_on_rails:doctor -- --json | ruby -rjson -e '
  report = JSON.parse($stdin.read)
  checks = report.fetch("checks")
  non_ok = checks.reject { |check| check["status"] == "ok" }
  unless report["ok"] && checks.size == 7 && non_ok.empty?
    abort("Expected 7 ok checks with ENV[CYPRESS]-gated VCR middleware, got #{checks.size}: #{non_ok.inspect}")
  end
' || vcr_status=$?
mv config/initializers/cypress_on_rails.rb.bak config/initializers/cypress_on_rails.rb
[ "$vcr_status" -eq 0 ]

rm -vf test/cypress/e2e/rails_examples/using_vcr.cy.js
cp -fv e2e_specs/cypress/force_login.cy.js test/cypress/e2e/
cp -fv e2e_specs/cypress/app_emails.cy.js test/cypress/e2e/

echo '-- cypress_on_rails:doctor'
RAILS_MAX_THREADS=1 bundle exec ./bin/rails cypress_on_rails:doctor
for mode in env flag; do
  if [ "$mode" = "env" ]; then
    output="$(RAILS_MAX_THREADS=1 DOCTOR_JSON=1 bundle exec ./bin/rails cypress_on_rails:doctor)"
  else
    output="$(RAILS_MAX_THREADS=1 bundle exec ./bin/rails cypress_on_rails:doctor -- --json)"
  fi
  printf '%s\n' "$output" | ruby -rjson -e '
    report = JSON.parse($stdin.read)
    checks = report.fetch("checks")
    non_ok = checks.reject { |check| check["status"] == "ok" }
    unless report["ok"] && checks.size == 7 && non_ok.empty?
      abort("Expected 7 ok doctor checks, got #{checks.size}: #{non_ok.inspect}")
    end
  '
done

echo '-- transactional server smoke test (Puma with more than one thread)'
# Boots a real server through CypressOnRails::Server with transactional_server
# enabled, drives concurrent writes and /cypress_rails_reset_state between two
# "specs", and is bounded by its own timeout so a hang fails instead of blocking
# CI. Runs before the long-lived server below so the two never share a port.
RAILS_MAX_THREADS=3 bundle exec ./bin/rails runner script/transactional_server_smoke_test.rb

echo '-- start rails server'
# make sure the server is not running
(kill -9 `cat ../server.pid` || true )

# One Puma process, even if the shell sets WEB_CONCURRENCY: sent mail lives in that process.
WEB_CONCURRENCY=0 bundle exec ./bin/rails server -p 5017 -e test -P ../server.pid &
sleep 2 # give rails a chance to start up correctly

echo '-- cypress run'
cp -fv ../cypress.config.js test/
cd test
npx cypress install
# if [ -z $CYPRESS_RECORD_KEY ]
# then
#     npx cypress run
# else
    npx cypress run # --record
# fi

echo '-- playwright install'
cd ..
bundle exec ./bin/rails g cypress_on_rails:install --install_folder=test --framework playwright --install_with=npm --force
rm -vf test/playwright/e2e/rails_examples/using_vcr.cy.js
cp -fv e2e_specs/playwright/force_login.spec.js test/playwright/e2e/
cp -fv e2e_specs/playwright/app_emails.spec.js test/playwright/e2e/

echo '-- cypress_on_rails:doctor (playwright)'
RAILS_MAX_THREADS=1 bundle exec ./bin/rails cypress_on_rails:doctor -- --json | ruby -rjson -e '
  report = JSON.parse($stdin.read)
  checks = report.fetch("checks")
  non_ok = checks.reject { |check| check["status"] == "ok" }
  unless report["ok"] && checks.size == 7 && non_ok.empty?
    abort("Expected 7 ok playwright doctor checks, got #{checks.size}: #{non_ok.inspect}")
  end
'

echo '-- playwright run'
cd test
cp -fv ../../playwright.config.js .
npx playwright install-deps
npx playwright install
# One worker: the specs share one server, its database and its sent-mail list, and another worker's clean would delete
# the rows force_login.spec.js creates.
npx playwright test test/playwright --workers=1
# npx playwright show-report

echo '-- stop rails server'
kill -9 `cat ../../server.pid` || true
