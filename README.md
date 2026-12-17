# Governator - g8r

curl|bash your servers into submission!

**PROJECT STATUS:** Pre-Alpha. Do Not Use.

## What's this?

<img src="docs/imgs/Governator-by-Kria.png" alt="" width="35%" align=right>

This is (or will be) a framework and collection of minimalist tools
which make it easy to provision and manage a modest fleet of (VPS) servers.

Governator sits somewhere between configuration managment (like Ansible)
and orchestration (like Kubernetes).
Like Ansible (or Puppet, or Chef),
Governator describes how to configure and/or update a fleet of servers.
Dabbling in orchestration,
g8r also has opinions on how to implement CI/CD workflows,
backups,
monitoring,
and routine system upgrades and updates over time.

Rather than create a whole suite of tools to describe,
implement and deploy server configurations,
g8r mainly uses shell scripts and web technology.

The code which provisions or updates any given server
is a collection of small shell scripts.
These scripts are generated and organized
using the exact same techniques as a static website generator:
a tree of content,
combining templates (Jinja2) and variables
(shell, YAML or JSON)
to generate shell scripts (/bin/sh instead of HTML).

Similarly,
rather than pushing instructions to the targets using ssh or a custom protocol,
servers pull their management scripts,
custom binaries (including docker images) and auxiliary data
from a static HTTP server.
Using curl, wget or any other standard tool.
Whether new updates need to be downloaded and applied (or not)
is communicated using HTTP's existing vocabulary
for checking for content updates.

There are a few keys to making this work:

   1. Security: URLs must be unguessable, unshared and served over HTTPS
   2. Symbolic links allow hosts to share templates
   3. Shell scripts install shell scripts that run shell scripts
   4. Updates are scheduled by:
      * cron
      * a custom tool reacting to something exciting in a log file
      * an impatient human

The goal of this repo is to help get you started with some working examples,
and document what rules to follow when you make your own updates.


## Getting Started

To get started,
decide where you will run the Governator Server
(a static web server with this repo installed).

Pick a folder (and user) for your Governator,
check out this repo and run the init script:

    git clone https://github.com/pagekite/g8r
    cd g8r
    ./g8r init

The tool will ask the following questions:

   1. What is the domain name for the hosts you are administering?
   2. Do you already have a running web server for static content?
   3. Where does your webserver read static content from? (A path)
   4. What e-mail address will you use for server-admin related mail?
   5. What is the public DNS domain name of this host?
   6. Create /usr/bin/$g8r_helper helper?

If you would rather configure things by hand,
the source of [tools/init.sh](tools/init.sh) should be relatively easy to read.

**Note:** If you don't have a public IP address and DNS name,
or just want to run this off a laptop or other personal computer,
you can use <https://pagekite.net/>
to expose your Governator Server to the web.
In this case,
you will provide your `kitename.pagekite.me` domain name
as the answer to question 5 above.
Note that managed servers will only be able to update themselves
when the Governator Server is online.


### Using the g8r tool

If you said yes to question 6 when running `g8r init`,
there will be a `g8r-example.org` tool on your path
which you can run to manage your Governated servers.
In the examples below we use `./g8r` to do the same thing.

Run it without arguments to get help:

    ./g8r

Or to get help about a specific topic:

    ./g8r help add-host

(FIXME: Much of the help is not yet written.)


### Adding and provisioning a host

To add a host (a static Caddy webserver) to your default domain:

    # add-host <hostname> <type> [<domain>]
    ./g8r add-host www web

If the server already exists and you know its public IP addresses,
this form is preferred:

    IPv4=10.2.3.4 IPv6=2001:DB8::1 ./g8r add-host www web

This creates the host definition,
and assigns it a URL secret which is used to bootstrap and download updates.
The secret is stored age-encrypted in the host directory
(`url-secret.age`, encrypted to the domain's `secrets-rcpts.txt`),
so the host directory names in `tree/` reveal nothing.
The tool will print out the host directory.
Run `./g8r make` to render and publish the host's scripts,
and `./g8r host-info www` to see the bootstrapping URL.

If the VPS already exists,
you can provision it manually by logging on to your VPS and running as root:

    curl https://bootstrapping/url/here/... |bash

Or if you have configured and enabled the [Linode integration](docs/LINODE.md),
you can create the VPS and bootstrap it like so:

    ./g8r deploy www

Once you have created and provisioned the server,
you may want to update /etc/hosts on your Governator Server:

    ./g8r etc-hosts

(Actually updating public DNS is a TODO/FIXME item.)


### Building, reviewing and publishing

`tree/` holds sources and configuration only.
`./g8r make` builds everything in `build/`,
a mirror of `tree/` made of symbolic links,
and by default publishes the result right away,
so hosts pick it up on their next update.

To review changes first,
add `g8r_auto_publish='n'` to `tree/000_base.vars`. Then:

    ./g8r make                   # build into build/
    ./g8r diff                   # which hosts would change
    ./g8r diff www.example.org   # the full diff for one host
    ./g8r publish                # publish all hosts

`./g8r publish` refuses to publish a host you have not reviewed,
or whose build changed since your last `./g8r diff`.
When it shows changes, `./g8r diff` also holds automated builds
for 30 minutes,
so they do not change what you are reviewing.
For longer work in `tree/`,
`./g8r hold` holds them until 06:00 the next morning,
and `./g8r release` lets them run again.
See `./g8r help hold`.

Changes made by automations then also wait for `./g8r publish`,
and canary `HOST_UPDATE` automations are not triggered
by a publish you run yourself.

Each publish is a new snapshot under `exposed/`.
The last 5 are kept,
and `./g8r publish --rollback <snapshot>` makes an older one live again.
See `./g8r help publish`.


### Adding another entire domain

    # add-domain <domain> [<var=value> ...]
    ./g8r add-domain example.net

This creates `tree/hosts-example.net/`.
Any extra `var=value` arguments are appended to its `000_base.vars`.
Add hosts to it by passing the domain as the third argument to `add-host`:

    ./g8r add-host www web example.net


### WireGuard Mesh

Hosts in a domain connect to each other over WireGuard
(the `100_wireguard` recipe),
unless `g8r_wireguard='n'` is set for the host or domain.
Each domain is its own mesh, on an IPv6 ULA network derived from its name.
`/etc/hosts` lists mesh addresses first,
as `<host>.wg.<domain>`, `<host>.<domain>` and `<host>`,
so most programs reach other hosts over the mesh.

A new host's peers learn its key when they next update:

    ./g8r update -d example.org

To put the Governator itself in a domain's mesh
(as `governator.wg.<domain>`):

    ./g8r wireguard example.org

Other machines, such as an admin's laptop, can join as extra peers:

    ./g8r wireguard example.org peer laptop <public-key>

See `./g8r help wireguard`.


### Firewall

The `100_firewall` recipe filters incoming traffic with nftables.
ICMP is always allowed, and unwanted traffic is rejected, not dropped.
Recipes declare their ports in `FIREWALL` fragments,
as public, internal, management or custom.
Internal ports accept the WireGuard mesh,
the addresses of every known host in the domain
and the Governator's addresses.
Metrics are internal,
but public (still password protected)
when the Governator has no known IPs and is not in the mesh.
Management ports, such as SSH,
only accept the Governator's addresses
and any listed in `g8r_firewall_mgmt_sources`;
with no such addresses known, they are open to all.

By default the firewall blocks nothing,
but logs what it would reject (prefix `g8r-fw: ` in the kernel log).
Check those logs,
then set `g8r_firewall='y'` for a host or domain to enforce the rules,
or `g8r_firewall='n'` to remove the firewall.
Any other value is treated as `log-only`
and reports the firewall as unhealthy.

Outgoing traffic is not blocked by default,
but new connections a healthy host should not make
are counted and logged (prefix `g8r-fw-out-<class>: `):
SSH, SMTP, DNS to unconfigured resolvers,
mining pool, IRC and Tor ports,
and any connection started by the users in `g8r_firewall_out_users`
(default `www-data nobody`).
Set `g8r_firewall='both'` to enforce the incoming rules
and also reject this outgoing traffic.
Any such traffic makes the firewall unhealthy
until its rules are next loaded.
The counters are exported as `g8r_firewall_*` metrics.


## A Word About Security

The security of the Governator rests on the same foundations
as the security of the web itself;
TLS encryption protects our secrets and
TLS certificates guarantee hosts fetch their settings from the right place.

This does mean if the web server hosting your Governator is compromised,
or you lose control over your DNS records or TLS certificates,
your Governated servers may be at risk.

This might be addressed at a later date.
But for now the assumption is that
the system should support automated CI/CD style updates,
leaving no choice but to trust the server anyway.

(This is comparable to Ansible running with a trusted control node.
And like Ansible,
the Governator takes extra steps (age encryption)
to protect the most sensitive secrets within the system itself.)


## But Why?

My lofty goal is to minimize the complexity
of the special purpose tools used to administer servers,
and rely on battle tested,
stable and *unlikely to change* tools and standards as much as possible.

Aside from these *standard tools*,
all of the code used to manage Governated servers
fits comfortably in this repository.
It's not a lot of code,
it can be read and understood - and customized.

Reducing dependencies and keeping the system as minimalist as possible,
should reduce the time spent on maintaining
and updating the administration tools themselves.
This goal is stability for years,
decades even.
Updating servers is necessary.
I would rather not have to also worry
about updating the tool I use to update the servers.

Also,
I'm a bit of a troll.
I can't wait to tell everyone I manage my infra using curl|bash.


## Credits and Thanks

Governator is (C) 2026,
Bjarni R. Einarsson <https://bre.klaki.net/> and
The Beanstalks Project ehf <https://pagekite.net/company/>.

The license for this collection of tools and code is MIT.
See [LICENSE.txt](LICENSE.txt) for details.

Many thanks to Kría for the cool gator.

