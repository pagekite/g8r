#!/usr/bin/make -f
#
# This is a magic Makefile which will use jinjatool.py to build a static
# website or g8r script tree. It knows how to ask jinjatool.py to calculate
# dependencies and update itself with whatever rules are necessary.
#
# g8r runs this in build/, a mirror of tree/ made of symlinks, so the
# generated files never land in tree/.
#
JINJATOOL_VARS = 000_base.vars:001_config.yml:002_config.json:009_automation.json
JINJATOOL_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
JINJATOOL := $(abspath $(JINJATOOL_ROOT)/../tools)/jinjatool.py
MP_RFC822 ?= $(abspath $(shell find -L . -name template.md-jinja |head -1))

MAKE = make JINJATOOL_ROOT=$(JINJATOOL_ROOT) JINJATOOL_VARS=$(JINJATOOL_VARS) JINJATOOL=$(JINJATOOL) MP_RFC822=$(MP_RFC822) \
            -f $(word 1,$(MAKEFILE_LIST)) --no-print-directory
EXCLUDE = grep -v -e /bin/ -e /canaries/ -e /hosts/ -e /skeletons/ -e /recipes
MAKE_ONLY ?= cat
TARGETS = find -L . -name \*.jinja* -o -name \*.md \
            |$(MAKE_ONLY) |$(EXCLUDE) \
            |grep -v -e '/\.' -e '.swp$$' -e '.py$$' -e '~$$' -e 'README.md' -e 'PLAN.md' |sort \
            |sed -e 's/md$$/html/g' \
                 -e 's/jinja-txt$$/txt/g' \
                 -e 's/jinja-rss$$/rss/g' \
                 -e 's/jinja-json$$/json/g' \
                 -e 's/jinja-js$$/js/g' \
                 -e 's/jinja-sh$$/sh/g' \
                 -e 's/jinja$$/html/g'

default:
	g8r make all

all:
	@find . -name '*.md.py' -mmin +15 |$(EXCLUDE) |xargs touch /dev/null
	@$(TARGETS) |xargs -r $(MAKE)

clean:
	@$(TARGETS) |xargs -r rm -f
	find . -name '.*.d' -type f -delete
	rm -f .depend .depend.up

loop: .depend
	@while [ 1 ]; do \
	  $(TARGETS) |xargs -r $(MAKE) \
            |grep -v 'up to date' \
            || sleep 1; \
         done

%.txt: %.jinja-txt
	LC_ALL=C JINJATOOL_ROOT=$(JINJATOOL_ROOT) JINJATOOL_VARS=$(JINJATOOL_VARS) $(JINJATOOL) --write-deps $<:$@

%.rss: %.jinja-rss
	LC_ALL=C JINJATOOL_ROOT=$(JINJATOOL_ROOT) JINJATOOL_VARS=$(JINJATOOL_VARS) $(JINJATOOL) --write-deps $<:$@

%.json: %.jinja-json
	LC_ALL=C JINJATOOL_ROOT=$(JINJATOOL_ROOT) JINJATOOL_VARS=$(JINJATOOL_VARS) $(JINJATOOL) --write-deps $<:$@

%.js: %.jinja-js
	LC_ALL=C JINJATOOL_ROOT=$(JINJATOOL_ROOT) JINJATOOL_VARS=$(JINJATOOL_VARS) $(JINJATOOL) --write-deps $<:$@

%.sh: %.jinja-sh
	LC_ALL=C JINJATOOL_ROOT=$(JINJATOOL_ROOT) JINJATOOL_VARS=$(JINJATOOL_VARS) $(JINJATOOL) --write-deps $<:$@
	chmod +x $@

%.html: %.jinja
	LC_ALL=C JINJATOOL_ROOT=$(JINJATOOL_ROOT) JINJATOOL_VARS=$(JINJATOOL_VARS) $(JINJATOOL) --write-deps $<:$@

%.html: %.md
	LC_ALL=C JINJATOOL_ROOT=$(JINJATOOL_ROOT) JINJATOOL_VARS=$(JINJATOOL_VARS) \
            $(JINJATOOL) --write-deps dir="`pwd`" MP_RFC822_FILE="$<" $(MP_RFC822):$@

%.jinja: %.jinja.py
	(cd $(<D); ./$(<F)) > $@

%.md: %.md.py
	(cd $(<D); ./$(<F)) > $@

.depend.up:
	touch .depend.up

# dir= applies to every following argument, so Markdown pages go last:
# they are rendered from the top directory, like the %.html: %.md rule.
.depend: Makefile .depend.up recipes skeletons
	find -L . -type f \
          |grep -e /bin/ -e '.jinja' -e '.py$$' -e '.vars$$' -e '.yml$$' \
          |$(MAKE_ONLY) \
          |xargs chmod o-rwx
	(export M=$(MP_RFC822); \
         export JINJATOOL_ROOT=$(JINJATOOL_ROOT); \
         export JINJATOOL_VARS=$(JINJATOOL_VARS); \
         $(JINJATOOL) --deps \
            `find . -name \*.jinja\* |$(EXCLUDE) |grep -v -e '/\.' -e .swp -e '\.py$$' |sort \
              |sed -e 's/^\(.*\)\.jinja-\(sh\|json\|js\|txt\|rss\)$$/&:\1.\2/' \
                   -e 's/^\(.*\)\.jinja$$/&:\1.html/'` \
            dir="$$PWD" \
            `find . -name \*.md |$(EXCLUDE) |grep -v -e README.md -e PLAN.md |sort \
              |sed -e "s|^\(.*\)\.md$$|MP_RFC822_FILE=& $$M:\1.html|"` \
        ) >.depend

include .depend
# Dependencies written by each render (see --write-deps in jinjatool.py).
# These follow template edits; .depend orders the very first build.
-include $(shell find . -name '.*.d' -type f)
