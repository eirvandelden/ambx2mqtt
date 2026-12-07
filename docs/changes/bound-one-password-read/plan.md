# Plan: bound the 1Password read

Author: Etienne van Delden. Status: accepted (2026-12-07). Type: bugfix. Delivery: autonomous. Codex review: no.

## Problem

A daemon that starts while 1Password is locked can wait forever for its broker credentials. On 30 Nov 2026 at 13:06 the daemon ran `op read --no-newline op://Familie/svc-mqtt/gebruikersnaam` (child pid 9664), and that read never returned. The daemon waited three days. It never scanned USB and never reached the broker, so every amBX set vanished from Home Assistant. A restart with 1Password unlocked fixed it on 3 Dec 2026 at 15:10.

## Proposed outcome

A 1Password read that has not answered within 60 seconds is given up. The `op` process of that read is stopped, not left running. The daemon exits with a message that says the read timed out and names the reference, never the secret. launchd starts the daemon again, so the sets come back on their own once 1Password is unlocked.

## Affected users and systems

- The daemon at startup: `Installation#client` reveals the broker username, then the password, through `Secret#reveal`.
- launchd: `service/nl.eirvandelden.ambx2mqtt.plist` has `KeepAlive` true and `ThrottleInterval` 30. It already restarts the daemon after an exit. Unchanged.
- The log `~/Library/Logs/ambx2mqtt.log`: launchd writes stdout and stderr there, so `bin/ambx2mqtt`'s abort message lands in it.
- Home Assistant: sees the sets again once a restart finds 1Password unlocked.
- Readers of the README troubleshooting table.

## Constraints

- Standard library only. No new dependencies (playbook rule 11).
- Tests never run real `op` and never touch 1Password. `StandInShell` drives `Secret`. `shell_test.rb` runs only `sh` and `sleep`.
- A message names the reference, never the secret. Never print or log the resolved secret.
- Bugfix: the regression tests come first and fail before the fix.
- `Timeout.timeout` around `Open3.capture2` does not kill the child and must not be used.
- Permissions approved for autonomous delivery: none needed. No gems, no system tools, no migrations, no deploy or plist edits (rules 8, 9, 11, 12, 13). Any of these becomes a stop-and-ask.

## In scope

- A 60 second bound on each 1Password read.
- Stopping and reaping the `op` process of a read that times out, or of a read that is interrupted (launchd SIGTERM, Ctrl-C).
- A timeout message that differs from the refusal message.
- One new row in the README "When something is wrong" table.

## Out of scope

- An in-process retry loop. launchd already retries.
- A configurable timeout, or any new configuration key.
- Changes to `bin/ambx2mqtt`, `Configuration`, `Installation` or the launchd plist.
- Killing `op`'s descendants through a process group.
- The misleading message when `op` is not installed (`Errno::ENOENT` reaches `bin/ambx2mqtt`'s "cannot find a configuration file"). This exists today. Propose it as a separate change.
- The `libambx` USB context leak.

## Acceptance criteria

- 1Password is locked and does not answer: after 60 seconds the daemon gives up and exits with "reading op://Familie/svc-mqtt/gebruikersnaam from 1Password timed out after 60 seconds. Unlock 1Password and try again."
- The daemon gave up on a read: no `op read` process from that attempt is still running.
- The daemon is stopped while it waits for 1Password: the `op read` process of that wait is stopped too.
- 1Password answers but refuses: the message still says "1Password would not give up op://…" and never says "timed out".
- 1Password answers with the password "hunter2": the daemon gets "hunter2", and no message ever shows "hunter2".
- 1Password is unlocked: the daemon reads the username and password as before.
- A reader of the README who sees the timeout line finds what it means and what to do.

## Decisions

- Time out the `op read`, abort, and let launchd retry; no in-process retry loop — `bin/ambx2mqtt` already aborts on `CannotReadSecret`, and launchd (`KeepAlive`, `ThrottleInterval` 30) already restarts.
- Timeout is 60 seconds, a constant, not configurable — time to answer a Touch ID or unlock prompt; earlier failures returned within about 35 s; while locked, about one restart a minute (`ThrottleInterval` 30 is a minimum gap between launches, and a 60 s run already exceeds it).
- The timeout shows in the log only through `bin/ambx2mqtt`'s abort message; `Secret` writes no log line — one line per failed start, no duplicate.
- Build a deep `Shell` object (`Shell#output_of(*command, within:)`) that spawns, reads, kills and reaps; `Secret` only turns its two errors into `CannotReadSecret` — the kill also runs when the read is interrupted, one deadline covers the whole read, and real-process tests prove the kill and the reap.
- Kill `op`'s pid only, not a process group — `op` may need the terminal in a manual run, and a separate process group would stop it there.
- No Codex review of the diff; the Claude reviewer agent reviews alone — a small, well-tested change. Codex still critiques this plan.
- Roomy deadlines in `shell_test.rb`: `within: 2` for timeouts, generous elapsed bounds, a readiness handshake before an interrupt — load-tolerant on a busy CI runner; a few seconds of test time.

## Open questions

None.

## Design

### Domain terms

No `GLOSSARY.md` exists yet. Terms proposed for the glossary on acceptance:

- **1Password reference** — a configuration value starting with `op://` that says where in 1Password a secret lives; messages name it, never the secret.
- **Read timeout** — the fixed 60 seconds a 1Password read may take before the daemon gives up and exits.

Code terms (not glossary entries): `Shell` runs a command that must finish by a deadline and returns what it printed. `Shell::TimedOut`: still running at the deadline. `Shell::Failed`: finished with a non-zero exit.

### Diagrams

Before:

```mermaid
classDiagram
  class Configuration {
    +broker_username() Secret
    +broker_password() Secret
  }
  class Installation {
    +client() MQTT_Client
  }
  class Secret {
    +reveal() String
  }
  class Open3 {
    +capture2(command) Array
  }
  Configuration --> Secret : builds
  Installation --> Secret : reveal
  Secret --> Open3 : capture2, no deadline
```

After:

```mermaid
classDiagram
  class Configuration {
    +broker_username() Secret
    +broker_password() Secret
  }
  class Installation {
    +client() MQTT_Client
  }
  class Secret {
    +READ_TIMEOUT = 60
    +reveal() String
    +to_s() String
  }
  class Shell {
    +output_of(command, within) String
  }
  class StandInShell {
    +output_of(command, within) String
    +ran
    +within
  }
  class CannotReadSecret
  Configuration --> Secret : builds
  Installation --> Secret : reveal
  Secret --> Shell : output_of
  StandInShell ..|> Shell : stands in for (tests)
  Shell ..> TimedOut : raises at deadline
  Shell ..> Failed : raises on non-zero exit
  Secret ..> CannotReadSecret : raises
```

```mermaid
sequenceDiagram
  participant B as bin/ambx2mqtt
  participant S as Secret
  participant Sh as Shell
  participant O as op
  B ->> S : reveal
  S ->> Sh : output_of("op","read","--no-newline",ref, within: 60)
  Sh ->> O : Open3.popen2(*command)
  Sh ->> Sh : reader thread reads stdout; join reader, waiter until deadline
  Note over Sh,O : deadline passes
  Sh ->> O : Process.kill(:KILL, pid) (in ensure)
  Sh ->> Sh : waiter.join (reaped)
  Sh -->> S : raise Shell::TimedOut
  S -->> B : raise CannotReadSecret "reading op://… from 1Password timed out after 60 seconds"
  B ->> B : abort(message + ". Unlock 1Password and try again.")
```

### Signatures

`Ambx2mqtt::Shell` (new, `lib/ambx2mqtt/shell.rb`): runs a command that must finish by a deadline, and returns what the command printed.

```ruby
class TimedOut < StandardError; end   # the command was still running at its deadline
class Failed < StandardError; end     # the command finished with a non-zero exit

#: (*String command, within: Numeric) -> String
def output_of(*command, within:)
```

Mechanics, all stdlib:

- Interrupt protection: the whole call runs inside `Thread.handle_interrupt(Object => :never)`. Only the waits run inside a nested `Thread.handle_interrupt(Object => :immediate)`. An `Interrupt` or a `SignalException` (launchd SIGTERM, Ctrl-C SIGINT) therefore lands only during a wait. Spawning, assigning the handles and the cleanup cannot be cut short. An interrupt that arrives outside a wait is deferred until cleanup is done. The original exception propagates unchanged after cleanup.
- Spawn: `Open3.popen2(*command)` (non-block form), then `input.close`, so `op` cannot wait for typed input (as `capture2` does today).
- Read: a background `Thread.new { output.read }` with `report_on_exception = false` drains stdout while the main thread waits, so the child never blocks on a full pipe.
- Wait: `Thread#join(seconds_left)` on the reader, then on the waiter, against one deadline from `Process.clock_gettime(Process::CLOCK_MONOTONIC)`. A `nil` join raises `TimedOut`. The exit status comes from `waiter.value`.
- Non-zero exit: raises `Failed`. Messages hold only `command.first` and the `Process::Status`, never the output.
- Cleanup in `ensure`, in this order: when the waiter is alive, `Process.kill(:KILL, waiter.pid)`, rescuing `Errno::ESRCH` (finished in the race window); `waiter.join` (reaps the child); `reader.kill` and `reader.join` (the reader stops before its pipe closes, so no `IOError` trace); `output.close`.
- stderr is not piped. It goes to the daemon's own stderr, as now. What `op` itself writes there is outside the application's messages; `op read` writes errors there, never the secret.

`Ambx2mqtt::Secret` (changed): a configuration value that says where a secret lives rather than holding it. Public interface unchanged.

```ruby
READ_TIMEOUT = 60

#: (untyped value, ?shell: Shell) -> void
def initialize(value, shell: Shell.new)   # default was Open3

#: () -> untyped
def reveal                                # unchanged

#: () -> String
def to_s                                  # unchanged; alias inspect
```

Private `read_from_one_password` calls `@shell.output_of(ONE_PASSWORD, "read", "--no-newline", @value, within: READ_TIMEOUT)`. It rescues `Shell::TimedOut` into `CannotReadSecret, "reading #{@value} from 1Password timed out after #{READ_TIMEOUT} seconds"` and `Shell::Failed` into `CannotReadSecret, "1Password would not give up #{@value}"`.

`StandInShell` (test support, changed): stands in for `Shell`, records the command and the deadline it was given, and acts out each outcome.

```ruby
#: (?String output, ?success: bool, ?times_out: bool) -> void
def initialize(output = "", success: true, times_out: false)

#: (*String command, within: Numeric) -> String   # raises Shell::TimedOut / Shell::Failed when told to
def output_of(*command, within:)

attr_reader :ran, :within
```

Not checked: ambx2mqtt declined Steep and rbs_rails (no Steepfile, no `steep` in the Gemfile). The `#:` comments document the shapes.

### Complexity

- No database, no queries.
- Each `reveal` of a 1Password reference costs one child process, two threads (the `Open3` waiter and the reader) and two pipes. A plain value spawns nothing, as now.
- `output_of` returns or raises within `within` seconds plus the kill and reap time.
- Locked 1Password: the username read times out after 60 s and the daemon exits before the password read. If the username read succeeds and the password read hangs, a start takes at most about 120 s.
- With 1Password locked, launchd starts the daemon again under its existing policy: `ThrottleInterval` 30 is a minimum gap between launches, and a 60 s run already exceeds it, so about one `op` a minute. Each is killed, so they never pile up.

### Invariants

1. No command that `output_of` started is still running or unreaped when it returns or raises, whether it succeeded, failed, timed out or was interrupted. Enforced by the cleanup in `Shell#output_of`'s `ensure`, which interrupts cannot cut short.
2. `output_of` returns or raises within `within` seconds plus kill time, also when the command closes stdout and keeps running. Enforced by the single monotonic deadline shared by both joins.
3. A command that prints more than a pipe holds cannot deadlock against `output_of`. Enforced by the reader thread. (Output that is slow enough can still exceed the deadline; that is a real timeout.)
4. No `Shell` error message holds what the command printed, also after partial output. Enforced by the messages using only the command name and status.
5. `CannotReadSecret` names the reference, never the secret; a timeout says "timed out", a refusal says "would not give up". Enforced by the two `rescue` clauses in `Secret#read_from_one_password`.
6. A 1Password read waits at most 60 seconds, and that number is not configurable. Enforced by `Secret::READ_TIMEOUT` passed as `within:`, with no configuration key.

### Alternatives

- Chosen: the deep `Shell` object above.
- Rejected: a `Shell.capture2(*command, timeout:)` module that keeps today's `[output, status]` shape and raises `Timeout::Error`. Smallest diff, but the seam is a return pair plus a generic `Timeout::Error`, and `Secret` would keep reading a process status. `Shell` owns process handling outright and gives `Secret` two named errors.
- Rejected: spawn, wait and kill inline in `Secret`. `Secret` would mix domain intent with process handling, and its tests could not drive the kill without a real process.

## Design decisions

- SIGKILL at once, no SIGTERM first: `op read` is read-only and has nothing to tidy up; a certain kill beats a graceful one here.
- The default shell moves from `Open3` to `Shell.new` inside `Secret`, so `Configuration` keeps calling `Secret.new(value)` unchanged.
- `Thread.handle_interrupt` guards spawn and cleanup, so a launchd SIGTERM or a Ctrl-C can never leave `op` running or unreaped; only the waits accept interrupts.
- The 60 second decision's rationale is corrected after the critique: `ThrottleInterval` 30 is a minimum gap between launches, not a fixed delay after an exit, so a locked 1Password means about one restart a minute, not one every 90 s. The decision itself stands.
- Message wording starts lower case ("reading op://…") to match `bin/ambx2mqtt`'s other abort lines and its appended ". Unlock 1Password and try again."

## Integration points

- `bin/ambx2mqtt` rescues `CannotReadSecret` and aborts with its message plus ". Unlock 1Password and try again." Unchanged.
- launchd restarts the daemon after the abort. Unchanged.
- The `op` CLI and the 1Password app. Only the way the daemon waits on `op` changes.

## Files that change

- `lib/ambx2mqtt/shell.rb` — new: `Shell`, `Shell::TimedOut`, `Shell::Failed`.
- `lib/ambx2mqtt.rb` — `require "ambx2mqtt/shell"` before `ambx2mqtt/secret`.
- `lib/ambx2mqtt/secret.rb` — `READ_TIMEOUT`, default `shell: Shell.new`, `output_of` call, two `rescue` clauses.
- `test/support/stand_in_shell.rb` — `output_of(*command, within:)`, `times_out:`, `attr_reader :within`; raises `Shell::Failed` for `success: false`.
- `test/ambx2mqtt/secret_test.rb` — new timeout and deadline tests; stronger refusal test.
- `test/ambx2mqtt/shell_test.rb` — new, real `sh` and `sleep` processes.
- `README.md` — one row in "When something is wrong": `reading op://... from 1Password timed out after 60 seconds` | 1Password is locked and did not answer. The daemon stops the read and exits, and the service starts it again. Unlock 1Password.

## Order of work

1. Write the regression test `ShellTest#test_a_command_still_running_at_its_deadline_is_given_up` (`sleep 30`, `within: 2`, elapsed under 10 s). Run it. Watch it fail: `Ambx2mqtt::Shell` does not exist, so nothing can bound a command today.
2. Write the remaining `ShellTest` tests from `## Proof`. Run them. Watch them fail for the same reason.
3. Build `Shell#output_of` until `shell_test.rb` is green.
4. Change `StandInShell` to `output_of(*command, within:)`, and write the new and strengthened `SecretTest` tests. Run them. Watch them fail because `Secret` still calls `capture2` and knows no timeout.
5. Change `Secret` to use `Shell` and `READ_TIMEOUT`. Run `secret_test.rb`, then the full suite.
6. Add the README row.
7. `bundle exec rubocop` on every touched file; `bundle exec bundler-audit check --update`.
8. Verify by hand, and record each with `delivery-evidence`:
   - Hang: in a scratch directory, write a fake `op` script that runs `exec sleep 600`, and a scratch config whose broker username is `op://Familie/svc-mqtt/gebruikersnaam`. Run `PATH=<scratch dir>:$PATH bin/ambx2mqtt --config <scratch config>`. Expect an exit after about 60 s, exit status 1, and exactly one line on stderr: `reading op://Familie/svc-mqtt/gebruikersnaam from 1Password timed out after 60 seconds. Unlock 1Password and try again.` Then `pgrep -fl "sleep 600"` finds nothing.
   - Refusal: a fake `op` that prints `hunter2` and exits 1. Expect the "would not give up" line, and no `hunter2` anywhere in the output.
   - Real 1Password, unlocked: start the daemon with the real config. Expect it to read both credentials and reach the broker, as before.
   - Limits: a really locked 1Password may refuse promptly instead of hanging, so the hang is proven with the fake `op`. Recovery under launchd after unlocking is not exercised; the plist is unchanged.

## Risks

- The real-process tests depend on POSIX `sh`, `sleep` and timing. Roomy deadlines, generous elapsed bounds and a readiness handshake make them load-tolerant, not flake-proof.
- SIGKILL to `op`'s pid only: a descendant of `op` that holds stdout open could keep the reader blocked until the deadline, then survive the kill. Accepted: today `op read` spawns no such descendant, and the deadline still bounds the wait.
- `waiter.join` after SIGKILL has no limit. It only blocks if the process is in uninterruptible kernel sleep.
- `Thread.handle_interrupt` defers an interrupt that arrives during spawn or cleanup. A Ctrl-C then takes effect a few milliseconds later, after the child is reaped.
- `StandInShell` can drift from `Shell`. The contract test in `shell_test.rb` guards the `output_of` parameters.
- Rejected: in-process retry with backoff (duplicates launchd); a configurable timeout (a new config surface nobody asked for); a 30 second timeout (more restarts, more unlock prompts); a process-group kill (stops `op` when it needs the terminal in a manual run).

## Proof

- Locked 1Password, read gives up with the timeout message → `test/ambx2mqtt/secret_test.rb` `test_a_read_one_password_never_answers_is_given_up_naming_the_reference`, and `test/ambx2mqtt/shell_test.rb` `test_a_command_still_running_at_its_deadline_is_given_up`; end to end, check: Order of work step 8, "Hang".
- Read waits 60 seconds → `test/ambx2mqtt/secret_test.rb` `test_a_read_from_one_password_waits_at_most_a_minute`.
- No `op` survives a timed-out read → `test/ambx2mqtt/shell_test.rb` `test_a_command_given_up_on_is_stopped_and_reaped`.
- An interrupted read stops `op` → `test/ambx2mqtt/shell_test.rb` `test_a_command_is_stopped_when_an_interrupt_arrives`, `test_a_command_is_stopped_when_the_service_is_told_to_stop`.
- Refusal keeps its own message → `test/ambx2mqtt/secret_test.rb` `test_a_secret_that_cannot_be_read_says_where_it_was_looking_and_not_what_it_found` (strengthened: the stand-in prints "hunter2" and fails; the message includes "would not give up" and the reference, refutes "timed out" and "hunter2"); end to end, check: Order of work step 8, "Refusal".
- The secret never shows in a message → `test/ambx2mqtt/shell_test.rb` `test_a_command_that_fails_does_not_repeat_what_it_printed`, `test_a_command_given_up_on_after_printing_does_not_repeat_it`, and the strengthened refusal test.
- Unlocked 1Password reads as before → `test/ambx2mqtt/secret_test.rb` `test_a_password_kept_in_one_password_is_read_from_there`, and `test/ambx2mqtt/shell_test.rb` `test_a_command_gives_back_what_it_printed`; with real 1Password, check: Order of work step 8, "Real 1Password, unlocked".
- README covers the timeout line → check: `grep -n "timed out after 60 seconds" README.md`.
- Invariant 1: no started command outlives `output_of`, enforced by the uninterruptible cleanup in `Shell#output_of`'s `ensure` → `shell_test.rb` `test_a_command_that_finishes_is_reaped`, `test_a_command_that_fails_is_reaped`, `test_a_command_given_up_on_is_stopped_and_reaped`, `test_a_command_is_stopped_when_an_interrupt_arrives`, `test_a_command_is_stopped_when_the_service_is_told_to_stop`.
- Invariant 2: one deadline bounds the whole call, enforced by the shared monotonic deadline → `shell_test.rb` `test_a_command_that_closes_its_output_and_keeps_running_is_given_up`, `test_a_command_still_running_at_its_deadline_is_given_up` (both assert elapsed under 10 s with `within: 2`).
- Invariant 3: a full pipe cannot deadlock, enforced by the reader thread → `shell_test.rb` `test_a_command_that_prints_more_than_a_pipe_holds_still_finishes`.
- Invariant 4: no `Shell` message repeats output → `shell_test.rb` `test_a_command_that_fails_does_not_repeat_what_it_printed`, `test_a_command_given_up_on_after_printing_does_not_repeat_it`.
- Invariant 5: timeout and refusal messages differ and name only the reference → `secret_test.rb` `test_a_read_one_password_never_answers_is_given_up_naming_the_reference`, strengthened refusal test.
- Invariant 6: the read timeout is 60 and fixed → `secret_test.rb` `test_a_read_from_one_password_waits_at_most_a_minute`.
- The stand-in speaks `Shell`'s message → `shell_test.rb` `test_the_stand_in_takes_the_same_arguments_as_the_shell`.

Per changed file, the unit tests expected:

- `lib/ambx2mqtt/shell.rb`: `Shell#output_of gives back what the command printed`, `still finishes past a full pipe`, `raises Failed without repeating the output`, `raises TimedOut at the deadline`, `raises TimedOut when the command closes its output and keeps running`, `raises TimedOut without repeating partial output`, `reaps a command that finished or failed`, `stops and reaps a command it gave up on`, `stops and reaps the command on Interrupt and on SIGTERM, then re-raises the same exception`.
- `lib/ambx2mqtt/secret.rb`: `Secret#reveal reads a 1Password reference through the shell`, `asks for READ_TIMEOUT`, `raises CannotReadSecret naming the reference on a timeout`, `raises CannotReadSecret "would not give up" on a refusal`, plain values and `to_s`/`inspect` unchanged.

Test setup: `StandInShell` drives `Secret` (`times_out: true`; `success: false` with output "hunter2"). `shell_test.rb` runs only `sh` and `sleep`, never `op`: `sh -c 'printf hunter2'`, `sh -c 'head -c 1000000 /dev/zero'`, `sh -c 'printf hunter2; exit 1'`, `sleep 30`, `sh -c 'exec >&-; exec sleep 30'`, `sh -c 'printf part; exec sleep 30'`. Reap and kill tests run `sh -c 'echo $$ > "$1"; <rest>' sh <tmpfile>` and, afterwards, read the pid (a missing or empty pid file fails the test with a clear message) and assert both `Process.kill(0, pid)` raises `Errno::ESRCH` (a zombie still answers signal 0) and `Process.wait(pid)` raises `Errno::ECHILD`. Interrupt tests call `output_of(within: 30)` in a `Thread`, wait up to 10 s for a non-empty pid file (the readiness handshake), then `thread.raise(Interrupt)` or `thread.raise(SignalException.new("TERM"))`, and assert `thread.join` re-raises that same exception. Every test kills any pid it read in its own `ensure`, so a failed assertion leaves no process behind.

---
Domain skills applied: object-oriented-design, software-design, ruby-style, rails-testing (Minitest), glossary, diagrams.

## Critique

### Round 1 (Codex gpt-6.1-sol)

- Interrupt cleanup is not atomic: an interrupt inside `popen2` or during cleanup can leave the child unreaped → fixed (spawn, handle assignment and cleanup run under `Thread.handle_interrupt` set to `:never`, only the waits accept interrupts; separate Interrupt and SIGTERM tests that assert the same exception is re-raised)
  - A dedicated test that interrupts during cleanup itself is not added: the deferral is by construction, and timing such a test reliably is not possible.
- Cleanup leaves the reader thread unmanaged; closing its pipe raises `IOError` and prints a thread traceback → fixed (`report_on_exception = false`; cleanup order is kill, `waiter.join`, `reader.kill` and `reader.join`, then `output.close`)
- The tests do not prove the single deadline or every cleanup outcome → fixed (added closes-stdout-and-keeps-running, partial-output-then-hang, reaped-after-success and reaped-after-failure tests; elapsed bounds; `ECHILD` alongside `ESRCH`; status from `waiter.value`)
- Five seconds of pid polling cannot protect a one second deadline → fixed (timeouts use `within: 2`; a missing pid file fails clearly; interrupt tests use a readiness handshake with `within: 30`; tests kill any pid they read in `ensure`; wording changed to load-tolerant, not flake-proof)
- The first failing tests do not demonstrate the original bug through `Secret#reveal` → dismissed: a real hanging command through `Secret#reveal` must wait the full 60 s, because the read timeout is a fixed constant by decision; the bound is proven at `Shell`, where the deadline is a parameter, and end to end by the fake `op` check in step 8. The order of work now builds `Shell` first, so each `Secret` test fails because `Secret` knows no timeout.
- The 90 second restart claim misreads `ThrottleInterval` → fixed (Decisions rationale, Complexity and Design decisions now say about one restart a minute under launchd's existing policy)
- The Proof list does not establish the executable's exit and message contract, refusal redaction or the real 1Password path → fixed (step 8 runs `bin/ambx2mqtt` against a fake `op` for the hang and the refusal, checking exit status, the exact single line and no secret; the refusal stand-in now prints "hunter2"; real unlocked 1Password is a separate check; launchd recovery is recorded as a limit; inherited `op` stderr noted under Signatures)
  - An automated executable test is not added: its timeout case would take the full 60 s for the same reason as the dismissed finding above.
- The rejected alternative claims a return shape leaks interrupted children; the large-output invariant overclaims → fixed (alternative now rejected on ownership and error contract; invariant 3 reworded as no pipe-backpressure deadlock)
