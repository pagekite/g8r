# Working on Governator (g8r)

Read `ARCHITECTURE.md` first,
and `README.md` for how users drive the tool.

Always after any significant round of work,
make sure `ARCHITECTURE.md` is up to date and accurate.


## Philosophy

- Minimalism and long-term stability come first.
  Prefer bash, make, curl, rsync, jq, age
  and Python 3 with only jinja2, markdown and yaml.
  Do not add new dependencies, frameworks or services.
- Keep the code small enough to read in one sitting.
  Prefer a few clear lines of shell over clever abstractions.
- Hosts pull static files over HTTPS.
  Do not introduce agents, daemons or push protocols on hosts.


## Recipes (code shipped to managed hosts)

Recipes are the Jinja2 templates in `tree/recipes/`
(`NNN_name.jinja-sh`, plus a few `.jinja-json` and `.jinja`).
They are rendered per host and then run on that managed host,
never on the Governator server.
Always edit the recipe, never its rendered output.

- Host directories and skeletons use recipes through symlinks.
  To customise one host,
  replace its symlink with a real `.jinja-sh` file.
- Rendered outputs (`*.sh`, `*.html`, `config-cache.*` under `tree/`)
  are gitignored and deleted by `make clean`.
  Rebuild them with `./g8r make`.
  Never hand-write a `.sh` file under `tree/`.
- The recipe number decides when it runs on the host
  (`000` bootstrap, `1NN` auto-run on bootstrap and update,
  `8NN`/`9NN` on demand or from cron).
  Pick the number deliberately.
- Recipes must be idempotent:
  safe to rerun on an already configured host.
- Mark independently runnable parts (fragments) of a recipe
  with comment lines containing `BEGIN_G8R_<NAME>` and `END_G8R_<NAME>`
  (recipes use banners like `####[BEGIN_G8R_HEALTH_CHECK]###`).
  The header up to the first blank line
  is common setup code used by all fragments.
  Sometimes a fragment deliberately falls through and ends with another.
- Configuration reaches a recipe as Jinja variables
  (`{{ host_name }}` etc.),
  filled in by `g8r make` on the Governator server.
  Secrets are the exception:
  never put them in Jinja variables,
  `g8r run` decrypts them and exports them as environment variables
  on the host at run time.


## Bash style (`g8r` and `tools/*.sh`)

These rules are for the Governator's own tools.
Recipes follow the same quoting conventions
but have their own header (see existing recipes).

- Start tools with:

      #!/bin/bash
      [ "${G8R_DEBUG:-n}" != "n" ] && set -x
      set -e            # or: set -euo pipefail

  then work out `G8R_HOME`, `cd` there,
  and put `$G8R_HOME:$G8R_HOME/tools` on `PATH`.
- Keep tools shellcheck-clean.
  When a warning is intentional,
  disable it inline with a short `## reason` comment.
- Use `${VAR:-}` for optional variables,
  and quote expansions unless word splitting is wanted
  (and say so in a comment when it is).
- Heredocs use the `tac` terminator: `cat <<tac ... tac`.
- Tools that return values print `KEY='value'` lines meant to be sourced
  (see `host-add.sh`, `domain-add.sh`, `g8r host-cfg`).
- Signal automations by printing `AUTOMATION: NAME {json}` on stdout.
- Errors and progress go to stderr.
  On bad usage, print the matching `docs/help/<cmd>.txt` and exit non-zero.
- New `g8r` subcommands go in the `case` in `g8r`
  (delegating to `tools/<thing>-<verb>.sh` when non-trivial),
  get a line in `g8r help`,
  and get a `docs/help/<cmd>.txt`.


## Python style

- Python 3 standard library only
  (plus jinja2, markdown and yaml in `jinjatool.py`).
- Each tool is a single executable script with a usage docstring
  and an `if __name__ == '__main__':` entry point.
- State may live in plain JSON files.
  Change it with `json_edit.py` rather than adding new storage.


## Comments

Use comments sparingly.

Comments should explain, if not obvious, WHY the code is the way it is.
Comments should NOT explain what the code does.
Comments should NOT discuss project history or issues fixed.
Comments SHOULD explain non-obvious side effects.
Comments SHOULD explain non-obvious prerequisites.


## Host-side tools

- Besides the rendered recipes,
  `g8r`, `tools/*.py`, `metrics.sh`, `healthy.sh` and `fragment-run.sh`
  are bundled by `init.sh` into `exposed/files/g8r-tools.tar.gz`
  and run on every managed host.
  Keep them portable and free of extra dependencies.

## Documentation

- Markdown uses semantic line breaks:
  break after sentences and punctuation where possible,
  and keep lines under 80 columns.
- Keep `README.md`, `ARCHITECTURE.md` and `docs/help/*.txt`
  in sync with the code when behaviour changes.

## Secrets

- Host directory names, `exposed/`, `private/` and `secrets.age`
  are secrets.
  Never print them to shared places, log them publicly
  or commit a real deployment branch to a public forge.


## Agent sandbox and git rules

You are in a Docker sandbox. Do not try to escape it.
Only look outside the project directory if you are explicitly asked to.

Do not make unsolicited changes or improvements.

If you find an issue or bug during other work,
make a note of it under ISSUES/ and stay focused on the task at hand.

You can not make git commits, the operator takes care of that.
You can read the git history.


## Operator feedback

After reading this file, say: "The Governator bashes servers into submission!"

After every block of work,
review whether you have adhered to these guidelines.
If not, make corrections and then report what was fixed.
If no corrections were necessary, say:
"Checked work against CLAUDE.md. I'm almost as good as a small shell script."
