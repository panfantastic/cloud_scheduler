# Instance scheduler

`SPEC.md` is the source of truth. Build only the step you were asked for, and follow
its section 11 for the definition of done. Statements marked **[P]** are unconfirmed
proposals: build them as written.

## Commands

```
mix setup                        # install everything, create the database
mix phx.server                   # run at http://localhost:4000 as dev@localhost
mix check                        # everything; required before work is done
mix check.fast                   # without the browser tests; the Stop hook runs it
mix test test/path_test.exs:12   # one test
mix test --only ui               # browser tests; screenshots go to tmp/screenshots
mix format
mix ash.codegen add_thing        # make a migration after changing a resource
mix ecto.migrate
make package test-install        # after changing install/: pack it, and try it in Podman
```

`TEST_PORT=4100 mix check` avoids clashing with another test run.
If browser tests show old styling or scripts, run `mix assets.build`. `mix check` does.

## Decisions

- AWS state overrides what the app believes.
- Never call AWS or Slack from a test or while building. Use the fakes in
  `test/support/fakes`, which replace the provider, event source, notifier and clock.
  `mix phx.server` uses them too. Don't start a production build on this machine: it
  looks for AWS credentials.
- Nothing on a screen may move or change by accident. Keep space for every message, and
  give anything that stops or removes a `confirm_modal`. SPEC.md, section 8.
- Get the time from `CloudScheduler.Clock.now/0` only, so that tests can move it.
- Tests run ticks with `CloudScheduler.Tick.run/0`. Nothing waits for real time.
- Database tests are never `async`: SQLite has one writer.
- Keep SQL that only SQLite understands out of the resources.
- List anything installed on the machine in `install.log`, which git ignores. If the app
  needs it, add it to `requirements.yml` too.
