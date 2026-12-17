# Governator (g8r) Architecture

g8r provisions and manages a small fleet of servers.
It treats server configuration like a **static website**:
templates and variables are rendered by `make` into shell scripts,
which are served over HTTPS.
Managed hosts **pull** those scripts with `curl`/`wget` and run them.


## Two kinds of code

The project contains two kinds of code that are easy to confuse:

**Recipes**
: Jinja2 templates in `tree/recipes/` (`NNN_name.jinja-sh`).
  They describe how to configure a managed host,
  similar to a Ansible role or playbook.
  `g8r make` renders each recipe once per host
  into `build/hosts-<domain>/host-<type>-<name>/NNN_name.sh`,
  and that rendered output runs **on the managed host**.
  You edit the recipe, never the rendered output.
  Users are expected to change and add recipes.

**The g8r system**
: `g8r` and `tools/`.
  This is the machinery that renders recipes, manages the inventory,
  runs automations and talks to hosts.
  Most of it runs **on the Governator server**.
  A small subset (`g8r`, `tools/*.py`, `metrics.sh`, `healthy.sh`,
  `fragment-run.sh`) is also bundled into `g8r-tools.tar.gz`
  and installed on each host to run the rendered recipes.

In this document "recipe" always means the first kind,
and "tool" means the second.


## Big picture

```
 GOVERNATOR SERVER
   tree/recipes/*.jinja-sh + vars          (sources and state only)
     |  g8r make: build-sync.sh mirrors tree/ as symlinks,
     |            make + tools/jinjatool.py run in build/
     v
   build/hosts-<domain>/host-<type>-<name>/*.sh  (rendered recipes)
     |  g8r diff (review), g8r publish
     v
   exposed/hosts -> hosts.<hex-time>/<url-secret>/*.sh  (snapshot)
     v
   static HTTPS web server  <-----------------------------+
     |                                                   |
 ----|---------------------------------------------------|----
     v                                                   |
 MANAGED HOST                                            |
   curl .../000_bootstrap.sh | bash      (once)          |
   900_update.sh (cron) wgets new rendered recipes,      |
     runs changed 1*.sh via `g8r run`                    |
   GET .../events/?bootstrapped=<secret>  ---------------+
                                          (lands in access log)
 ------------------------------------------------------------
 GOVERNATOR SERVER
   web server access log
     |
     v
   tools/automation_runner.py   (g8r system tools)
     -> event-handle.sh, update_variables.py, g8r make, ...
```

`g8r ssh`, `g8r push` and `g8r update` (over SSH)
are also available for when a person wants to act right away.

## Directory layout

`g8r`
: Single bash CLI.
  Server-side commands (`make`, `add-host`, `push`, `secrets`, ...)
  and host-side commands (`run`, `ls`, `run-fragment`, `secret-sh`).
  The same file is shipped to hosts.

`tools/`
: The g8r system's tools:
  `jinjatool.py` (renderer),
  `g8r.makefile`,
  `automation_runner.py`,
  `update_variables.py`,
  `json_edit.py`,
  metrics and backup helpers,
  and `*-add.sh`/`init.sh`.

`tree/`
: The "site source":
  variables, recipes, skeletons,
  per-domain and per-host directories,
  `automations.json`,
  and `status/` (runtime state, gitignored).
  Only sources and state: nothing is built here,
  and there is no Makefile.
  Automations write the variables they change here.

`build/`
: Where `g8r make` builds.
  `tools/build-sync.sh` mirrors `tree/`:
  real directories, and a relative symlink to the `tree/` path
  of every file (so a copied checkout builds its own `tree/`),
  plus `build/Makefile` → `tools/g8r.makefile`.
  Generated files are the only regular files in it.
  Tools must write to `tree/`, never through links in `build/`:
  replacing or removing a link makes `build/` disagree with `tree/`.
  Gitignored.

`tree/recipes/`
: Recipes:
  templates for code that runs on managed hosts
  (`NNN_name.jinja-sh`).

`tree/skeletons/<type>/`
: A host type:
  symlinks into `recipes/` plus default config.
  `add-host` copies one of these.

`tree/hosts-<domain>/host-<type>-<name>/`
: One directory per host.
  The `host-` prefix only makes `tree/` easier to read:
  URL secrets, canary links and VPS labels leave it out.
  `url-secret.age` holds its URL secret, age-encrypted
  to the domain's `secrets-rcpts.txt`
  (`tools/host-url-secret.sh`, cached decrypted in `build/.url-secrets`).

`tree/canaries/`
: Symlinks to hosts that get updates first,
  named `<type>-<name>.<domain>`.
  `g8r publish` emits `HOST_UPDATE` when their output changes.

`tree/<provider>/`
: VPS provider integration (`linode/`),
  used by `g8r deploy`.

`exposed/`
: Symlinked into the web root as `g8r-<domain>`.
  Only `hosts/`, `files/`, `events/` and `ui/` are reachable.
  `hosts` is a symlink to the live snapshot `hosts.<hex-time>/`,
  written by `g8r publish` (`tools/hosts-publish.sh`)
  from the generated files in `build/hosts-*/host-<type>-<name>/`,
  into `<url-secret>/`.
  Older snapshots are kept for `g8r publish --rollback`.
  `ui` links to `build/ui`.

`private/`
: Data that must never be served (such as fetched backups).
  Gitignored.

`docs/help/*.txt`
: Text printed by `g8r help <cmd>`
  and by commands used wrongly.

## Key design decisions

1. **Pull, not push.**
   Hosts fetch their own rendered recipes over plain HTTPS.
   The only server needed is a static web server.
   Conditional HTTP fetches (`wget -N`, by file time)
   decide whether anything changed.
   `g8r publish` writes a whole new snapshot and swaps one symlink,
   so hosts see the old set or the new one, never a mix.
   Unchanged files are hard-linked from the live snapshot
   to keep their times;
   a rollback gives restored files a fresh time,
   because `wget -N` skips files older than the host's copy.
   `g8r make` publishes by itself unless `g8r_auto_publish='n'`.
   Builds and publishes are serialized with `flock` on `build/.lock`.
   People get an error if one is already running,
   so they never publish a build they did not review;
   `g8r automate` sets `G8R_LOCK_WAIT=y`, so automations wait instead.
   Review is not locked:
   `g8r diff` records a fingerprint of each host's build it showed
   (`build/.reviewed.<user>`),
   and a manual `g8r publish` refuses hosts whose build changed since.
   `g8r hold` (`tools/build-hold.sh`, file `build/.hold`) asks the
   automation runner to defer the automations in `hold_defers`
   (normally `REBUILD`, `HOST_UPDATE`) until 06:00 or a given time;
   after it ends, the runner runs `REBUILD` once to catch up
   (also once at runner start).
   `g8r diff` takes a 30 minute hold if it shows changes
   and none is in force,
   and a manual `g8r publish` releases it.
2. **Secret URLs are the access control.**
   Each host has a URL secret ending in 12 random characters.
   It names the host's directory on the web server
   and identifies the host's events,
   so it must never be listed or logged publicly.
   It only exists in clear outside `tree/` and `build/` sources:
   it is age-encrypted in `url-secret.age`,
   recipes see the placeholder `@G8R_URL_SECRET@` (`host_g8r_secret`),
   and `g8r publish` substitutes it while copying to `exposed/`.
   So builds and `g8r diff` contain no URL secrets,
   and state in `tree/status/`, `private/backups/`
   and the manifests is keyed by FQDN.
   `tree/` still holds other private settings,
   so `init.sh` recommends a private git branch per deployment.
   With `g8r_governator_ips` set,
   hosts reach the Governator at those addresses:
   `000_bootstrap` and `101_etc-hosts` pin them in `/etc/hosts`,
   and the bootstrap command (`g8r host-info`, the Linode StackScript)
   uses `curl --resolve` with the first one,
   so DNS changes cannot redirect hosts.
3. **Static-site-generator build.**
   Everything is Jinja2 rendered by `jinjatool.py` and driven by `make`.
   jinjatool records which files each template opens and writes `.depend`,
   so only affected outputs are rebuilt.
   It records paths as seen from `build/` (not resolved through links),
   and records files even when they are missing:
   each missing one also gets an empty rule (like `gcc -MP`),
   so make builds it first if it has a rule for it,
   and otherwise carries on.
   An output that reads an optional file that never appears
   is therefore rebuilt on every `make`;
   publish only ships real changes.
   To avoid that, `build-sync.sh` creates empty (`{}`) state files
   that automations fill in later
   (`tree/status/*.json`, `tree/manifest-backups.json`).
   `.depend` is computed up front, before anything is built,
   so the first build runs in the right order;
   it is recomputed when sources are added or removed
   (`build-sync.sh` touches `.depend.up`).
   Each render also writes its own dependencies to `.<output>.d`
   (`--write-deps`, like `gcc -MD`), which make includes too,
   so editing a template to read a new file takes effect on the next build.
   After renaming or removing a template, delete `build/` and rebuild:
   its stale outputs and `.d` files are not cleaned up, and break `make`.
   Template extensions map to outputs:
   `.jinja-sh`→`.sh`,
   `.jinja-json`→`.json`,
   `.jinja`/`.md`→`.html`.
4. **Layered variables.**
   Starting from `JINJATOOL_ROOT` and going down to the output's directory,
   each level loads
   `000_base.vars` → `001_config.yml` → `002_config.json` →
   `009_automation.json`.
   Deeper levels override shallower ones (global → domain → host).
   Shell-style `.vars` files are also sourced by bash tools,
   so keep them `key='value'` only.
5. **Reuse through symlinks.**
   Hosts share recipes by symlinking them, not by copying.
   To customise one host,
   replace its symlink with a real file.
6. **Recipe numbering is behaviour.**
   On the host, rendered recipes run in lexicographic order.
   `000_bootstrap` runs once.
   `1NN_*` recipes run automatically on bootstrap and update.
   `8NN`/`9NN` recipes run on demand or from cron.
   `g8r run` skips a recipe whose rendered content has already run
   (use `--force` to override),
   and archives and logs every run under `/var/lib/g8r/logs`.
7. **Fragments.**
   A recipe can contain sections between `BEGIN_G8R_<NAME>`
   and `END_G8R_<NAME>` lines
   (for example `HEALTH_CHECK` or `BACKUPS`).
   `fragment-run.sh` runs the recipe's header
   (everything up to the first blank line)
   plus only that section,
   so each fragment can run on its own.
   `BACKUPS` fragments may do their own work,
   and report problems by appending a line to `$G8R_BACKUP_PROBLEMS`
   (a failing fragment is logged automatically).
   The `HEALTH_CHECK` of `900_hourly-cron` reports `backups` unhealthy
   unless that log is empty and was truncated by a run
   within the last 26 hours.
   `FIREWALL` fragments print `G8R_FW_PUBLIC`, `G8R_FW_INTERNAL`
   (the WireGuard mesh, the domain's known host IPs and the Governator's),
   `G8R_FW_MANAGEMENT`
   or `G8R_FW_CUSTOM` (`proto/port@src,src`) additions.
   `100_firewall` collects them into an nftables `inet g8r` table
   before the services start,
   keeps the old rules if any fragment fails,
   and reports `firewall` health from its own problem log.
   Management ports are open to all when no management sources
   (Governator IPs, its mesh address, `g8r_firewall_mgmt_sources`)
   are known.
   By default (`g8r_firewall='log-only'`) it blocks nothing,
   but logs what would be rejected (prefix `g8r-fw: `);
   `'y'` enforces the rules, rejecting the rest, and `'n'` removes the table.
   An output chain counts and logs suspect new connections per class
   (`out_ssh`, `out_smtp`, `out_dns`, `out_port`, `out_user`;
   prefix `g8r-fw-out-<class>: `),
   and with `'both'` also rejects them.
   `HEALTH_CHECK` exports all nftables counters as metrics
   and reports `firewall` unhealthy if any `out_*` counter is not zero.
   Counters restart from zero whenever the rules are loaded.
   When any downloaded script changed,
   `900_update` forces `100_firewall` to run before the other recipes,
   as their fragments may have changed.
8. **Events through the access log.**
   Hosts report in by requesting `…/events/?<event>=<url-secret>`.
   `event-handle.sh` only accepts a known URL secret,
   never a host name, so events cannot be forged.
   `automation_runner.py` tails the web log,
   turns matching lines into events,
   and runs automations in the fixed order given in `automations.json`,
   one at a time.
   A command can trigger a later automation
   by printing `AUTOMATION: NAME {json}`,
   and `run_once` prevents running the same thing twice.
   Cron-like `scheduled_events` match regexes against a formatted timestamp.
9. **State is JSON files.**
   Inventory (`host.json`, `009_automation.json`)
   and runtime status (`tree/status/*.json`) are plain JSON.
   They are changed with `json_edit.py`
   and copied between files by `update_variables.py`
   (for example,
   picking up versions from a manifest
   or applying canary versions everywhere).
   No database.
10. **Secrets with age.**
    Each domain has a `secrets.age` encrypted to the admin's SSH key.
    `g8r secrets -g <host>` re-encrypts the shared part
    plus the `#host=<name>` section to the host's own age id,
    which the host reported through an event.
    On the host,
    `g8r run` decrypts and sources it.
11. **WireGuard mesh per domain.**
    `100_wireguard` makes a key on the host and reports the public key
    (`?host=<url-secret>&wg_key=...`, URL-safe base64)
    into `host.json`, which reaches every host through `g8r_hosts`.
    Addresses need no allocation:
    `tree/jinja/wireguard.macros-jinja` derives a ULA /64
    from the domain name and each host's address from its name;
    the Governator is `::1`.
    The private key is only added to `/etc/wireguard/wg-g8r.conf`
    on the host, so it never appears in a recipe.
    `101_etc-hosts` puts its block first in `/etc/hosts`,
    with mesh addresses first in it.
    Hosts learn of new peers when they next update (`g8r update`).
    `g8r wireguard <domain>` (`tools/wireguard-governator.sh`)
    gives the Governator a key in `private/wireguard/`,
    records its public key and port in the domain's `009_automation.json`
    and configures it from the domain-level `wireguard-governator.sh`.
    Extra peers (`g8r wireguard <domain> peer`, `tools/wireguard-peer.sh`)
    are listed in the domain's `002_config.json` as `g8r_wireguard_peers`;
    hosts and the Governator accept them,
    and `recipes/wireguard-peer.jinja-txt` renders their config on demand.
    Recipes pick listening addresses with `tree/jinja/net.macros-jinja`
    (imported `with context`):
    `internal_ip` is the mesh address once the host is in the mesh,
    `mgmt_ip` once the Governator has joined too, otherwise both are blank,
    and `internal_listen(port)`/`mgmt_listen(port)` give `[ip]:port`
    or `:port` (every address).
    `after_mesh()` makes a service start after the mesh.
    Metrics listen on `mgmt_ip`;
    config-cache exposes `host_internal_ip` and `host_mgmt_ip`,
    which `metrics-get.sh` and the UI's metrics links use.
12. **Minimal, stable dependencies.**
    bash, make, curl/wget, rsync, flock, python3 (jinja2, markdown, yaml),
    age, jq.
    WireGuard (`wireguard-tools`) only where the mesh is used.
    The goal is tooling that keeps working for years without upkeep.

See `CLAUDE.md` for coding and style guidelines.
