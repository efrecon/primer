# Coding Conventions

This document provides some conventions to follow when coding the core of primer
or new installation steps:

## General Rules

+ Write in POSIX shell. It has its own and known limitations!
+ All code should pass the [shellcheck] linter. Exceptions are possible, but
  should be properly marked for linting exclusion using `# shellcheck disable=`,
  preferably with a description of the reason.
+ Make sure relevant global variables can be set from the environment and have
  good defaults.
+ Use as few dependencies as possible when calling external tools.
+ Do not expect GNU utilities installed, instead code for [busybox], alt. for
  both when the busybox implementation would be more complex or slower.
+ Document your code!
+ Write in British English: documentation, comments and messages, e.g.
  behaviour, colour, initialise, licence (the noun). Names from code, options,
  commands or external projects are kept as they are, e.g. `--color`.

  [shellcheck]: https://www.shellcheck.net/
  [busybox]: https://busybox.net/

## Core Development

+ All exported functions should start with `primer_`, contain only lowercase and
  underscores.
+ All internal functions should start with `_primer` (note the leading
  underscore), contain only lowercase and underscores.
+ Global variables that can be accessed from steps or internally in modules
  shoud start with `PRIMER_`, contain uppercase or underscores.
+ Internal modules should only container lowercase letters or underscores, no
  leading underscore.
+ No module should be called `step`.
+ Given a module named xxx
  + Its implementation should be placed directly in the directory `libexec` and
    named with the same name, followed by `.sh`, e.g. `xxx.sh`.
  + All exported functions should start with `primer_xxx_`.
  + All internal functions should start with `_primer_xxx_` (note the leading
    underscore).
  + All exported variables should start with `PRIMER_XXX_`. The `XXX` is the
    same as the name of the module, though in uppercase.
  + There should be as little exported variables as possible, preferably none.

## Developing Installation Steps

+ The name of a step can only contain lower case alphanumeric characters and
  underscores.
+ Given a step named xxx:
  + Its implementation should be named with the same name, followed by `.sh`,
    e.g. `xxx.sh`.
  + All exported functions should start with `primer_step_xxx_`.
  + All internal functions should start with `_primer_step_xxx_` (note the
    leading underscore).
  + All exported variables should start with `PRIMER_STEP_XXX_`. The `XXX` is
    the same as the name of the module, though in uppercase.
  + There should be as little exported variables as possible, preferably none.
  + A long step can move its helpers to *parts*: the `.sh` files of a
    directory named after the step, next to its implementation, e.g.
    `xxx/zram.sh` next to `xxx.sh`. [`swap`](../libexec/steps/swap.sh) is an
    example. Primer sources the parts right after `xxx.sh`, in alphabetical
    order. Parts only define internal functions, starting with
    `_primer_step_xxx_`: no code runs when they are loaded, and they never
    source each other. Settings, constants and `primer_step_xxx` stay in
    `xxx.sh`, where the `env` and `info` commands look for settings. The
    amalgamation inlines the parts after all steps.
  + Use parts once a step goes past about 400 lines, or earlier when it has
    independent backends or concerns, as the backends of
    [`firewall`](../libexec/steps/firewall.sh). Name parts after the concern,
    not the action, e.g. `apt.sh`, not `install.sh`, so that the code
    installing and cleaning the same thing stays together.

### Step Lifecycle

A step is a single function, `primer_step_xxx`, whose first argument is the
action to perform. [`timezone`](../libexec/steps/timezone.sh) is a short
example. When primer runs, it:

1. Reads the configuration files (`-c`, by default `primer.env` and
   `primer_<mac>.env`) and exports every variable they set. Steps declare
   their settings at the top of their file, as
   `PRIMER_STEP_XXX_YYY=${PRIMER_STEP_XXX_YYY:-default}`, so that values
   from the environment or the configuration files win over the defaults.
2. Calls `primer_step_xxx option --yyy value` once for each `--xxx:yyy`
   option given on the command line. Command-line options therefore win
   over the configuration files. The step sets the matching variable and
   should warn about options it does not know.
3. Calls `primer_step_xxx install` or `primer_step_xxx clean` for each step
   of `PRIMER_STEPS` (or `-s`), in that order. `clean` uses the same order
   as `install`, not the reverse.

Step files are found in `libexec/steps`, or in the directories given with
`-p`, and are only loaded, together with their parts, when a step is first
used. Primer aborts when the file does not define `primer_step_xxx`.

Each action must follow these rules:

+ `option`, without any further argument, prints the space-separated list of
  options the step accepts, e.g. `--location`. The `env` and `info` commands
  use it, together with the `PRIMER_STEP_XXX_` variables, to describe steps.
+ Primer runs with `set -eu`: a step that fails, or returns non-zero, stops
  the whole run, and the steps after it do not run. Return non-zero, with an
  error message, rather than continue in a half-installed state.
+ `install` should be safe to run again on a host where it already ran.
+ Downloads are verified (sha256 sum, signature) before anything is
  installed. A failed download or verification fails the step and installs
  nothing.
+ `clean` only removes what the step can prove it made: firewall rules
  carrying its marker, files identical to what `install` puts there,
  binaries at the version that `install` installs. Anything else is left in
  place, with a warning. When nothing can safely be removed, `clean` warns
  and succeeds.

## Tests

+ Tests live in `test/`, in files named `<name>.test.sh`. Each test is a
  function whose name starts with `test_`. `test/run.sh` discovers and runs
  them, see the [README](../README.md#testing).
+ Every function of a library module in `libexec/` has at least one unit test
  in `test/unit_<module>.test.sh`, named `test_<function>`, optionally followed
  by a suffix, e.g. `test_primer_os_packages_alpine`.
+ Every step has tests in `test/step_<step>.test.sh`.
+ Tests always run in containers, using the helpers from `test/lib.sh`:
  `in_container`, `primer_in` (the CLI) and `unit` (primer sourced in library
  mode). Images are fully qualified, e.g. `docker.io/library/alpine:3.24`, so
  they work with both docker and podman.
+ Assertions (`assert_equal`, `assert_match`, ...) run inside the containers.
  Replace external commands with `mock` (shell functions, or executables for
  names that are not valid function names) or `stub_bin` (executables, visible
  to child processes).
+ Tests that need privileged containers call `require_privileged` first, and
  `skip` explains why a test cannot run. Exit status 77 without a call to
  `skip` is a failure.
+ Tests, and the scripts run in containers, run with `set -e`, as primer does.
  `run`, `assert_true`, `assert_false` and `assert_exit` also run their command
  with `set -e`, in a subshell. Never call container helpers or functions under
  test in an `||`, `&&` or `if` context: it turns `set -e` off for the whole
  call, and hides failures in its middle.
+ `assert_true` and `assert_false` take no message argument: an extra argument
  goes to the command, and can make the assertion unable to fail.
+ Scripts run in containers must reach their end: an early `exit 0` fails the
  test, as it skips the remaining assertions. Release resources shared with the
  host, e.g. loop devices, with `at_exit`, never with a trap on `EXIT`.
+ Do not assume interface names: compare with `default_route_dev`, or use
  `primary_dev_or_skip`.
+ Test files and test functions declared as `test_name ()` are discovered too.
  Test the functions of `primer` itself in `test/primer.test.sh`.
+ Snippets passed to the container helpers are single-quoted on purpose, as
  they expand inside the containers. Start test files with
  `# shellcheck disable=SC2016` to keep [shellcheck] quiet about this.
+ When a test exposes a bug, fix the code, not the test.

## Documentation

+ Keep Markdown lines at 80 characters at most: wrap paragraphs and list items,
  without splitting inline code or links across lines. Split long commands in
  code blocks with `\` continuations.
+ Only lines that cannot be wrapped may be longer: verbatim program output in
  code blocks, and link reference definitions whose URL alone is too long.
