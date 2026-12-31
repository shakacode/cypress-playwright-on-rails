# Profiling slow test setup

The profiler shows where Rails spends its time on behalf of your tests: resetting the database,
running factories and scenarios, and answering commands. It is off by default. While it is off,
nothing is timed or written.

It is experimental: the settings, the report and the file format may still change.

Cypress queues commands and runs them later, so timing a `cy.app` call in a spec can measure the wait
instead of the work. The profiler runs inside Rails and times only the work itself.

## Turn it on

Set the variable for the Rails server the tests talk to. Keep `RAILS_ENV=test`: without it, hooks that
clean the database can run against your development data.

```shell
CYPRESS_ON_RAILS_PROFILE=1 RAILS_ENV=test bin/rails cypress:run
```

`1` and `true` turn it on; anything else leaves it off. You can also set it in
`config/initializers/cypress_on_rails.rb`:

```ruby
c.profiler_enabled = true
c.profiler_folder = 'tmp/cypress_on_rails_profile' # the default, relative to the server's working directory
```

Then print the report, in the same environment so that it reads the same settings. It works for
Playwright runs too:

```shell
RAILS_ENV=test bin/rails cypress:profile_report
```

```text
Rails time spent on test commands: 200.0 ms (6 timings, 1 files in /app/tmp/cypress_on_rails_profile)

By category, own time only (adds up to the time above)
category              own ms       share
database_reset         120.0       60.0%
factory                 60.0       30.0%
scenario                12.0        6.0%
response                 5.0        2.5%
command                  3.0        1.5%

Slowest by own time (6 of 6), total includes nested work
category         name                                           count    total ms      own ms      avg ms      p95 ms      max ms      failed
database_reset   clean                                              1       120.0       120.0       120.0       120.0       120.0           0
factory          create post                                        1        60.0        60.0        60.0        60.0        60.0           0
scenario         scenarios/basic                                    1        72.0        12.0        72.0        72.0        72.0           0
command          clean                                              1       123.0         3.0       123.0       123.0       123.0           0
response         scenarios/basic                                    1        75.0         3.0        75.0        75.0        75.0           0
response         clean                                              1       125.0         2.0       125.0       125.0       125.0           0
```

The report adds up every run in the folder. Delete the folder before a run you want to look at alone.

## What is measured

| Category | Measures |
| --- | --- |
| `response` | A whole command or state reset request, from the gem's middleware receiving it to the reply being ready |
| `command` | One app command file, such as `clean` or `factory_bot` |
| `scenario` | One app command under `scenarios/` |
| `database_reset` | Emptying the database: in the state reset endpoints, and in `app_commands/clean.rb` |
| `factory` | One factory, named by strategy, such as `create post`, however it was called |
| `factory_reload` | Loading the factory files again |
| `hook` | The `after_state_reset` hook |

Timings nest. *Total* includes nested work, so a scenario's total contains its factories. *Own*
leaves nested work out, so own times add up without counting anything twice. The report lists the
highest own time first, because that is where the time goes.

*Failed* counts work that raised an error or was interrupted, and requests answered with an error status.

Timings hold category, name, duration and whether the work failed. They leave out command options,
factory attributes and evaluated code.

## Existing apps: update `clean.rb`

`app_commands/clean.rb` belongs to your app, so upgrading the gem doesn't change it. Until you wrap its
cleaning code, the time shows under `command` instead of `database_reset`:

```ruby
CypressOnRails::Profiler.measure(:database_reset, 'clean') do
  DatabaseCleaner.strategy = :truncation
  DatabaseCleaner.clean
end
```

Use `measure` the same way, with any category and name, for other steps of your own commands. It always
runs the block and returns its result; the timing is added only when the profiler is on and a command or
state reset request is running.

## Find CI bottlenecks

Each server process writes its own file. Keep the folder from every CI job as an artifact, download
them all below one folder, and pass that folder to the report:

```shell
RAILS_ENV=test bin/rails "cypress:profile_report[path/to/downloaded/profiles]"
```

Times from parallel jobs are added together, so the total is work done, not how long the build took.

Only report on files from jobs you trust. The report prints the names in them, and a CI service may act on
some printed text, such as GitHub Actions workflow commands.

## Limitations

- Only work done in Rails for commands and state resets is measured. Page loads, browser time, Cypress's
  own commands, network time and time spent waiting for a free server thread are not.
- Middleware that runs before the gem's, and VCR requests, are not measured.
- The report doesn't say which spec or test caused the work.
- The first command also loads `e2e_helper.rb`, so its maximum is often far above its average.
- FactoryBot is timed through the notifications it sends, which report errors but not a `throw`. If a timeout
  on an older Ruby interrupts a factory that way, the factory counts as successful, while its command and
  response count as failed. FactoryGirl is not timed separately.
- Work a command starts in another thread, process or job is not measured separately. If the command waits
  for it, the wait counts as the command's own time.
- Timings are saved when a request ends, so a server killed during a request loses that request's timings.
- Profiling costs a little time per factory. Compare profiled runs with each other, not with unprofiled ones.
