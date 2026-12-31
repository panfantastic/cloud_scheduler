# To make a release and try it. On the server, the release has a Makefile of its own.

help:
	@echo "make setup         installs what is missing for a release, and asks first"
	@echo "make release       runs every check and test, then packs a release and its .deb"
	@echo "make package       only packs it"
	@echo "make deb           makes the .deb out of the packed release again"
	@echo "make test-install  tries the last one in throwaway Debian 12 and 13 machines, with Podman"
	@echo
	@echo "The guide is docs/install.md. To work on the app, see README.md."

setup:
	@bin/setup

release: ready check package

# Before the tests, which take minutes
ready:
	@bin/with-languages bin/check-release-tools

check:
	@bin/with-languages mix check

package:
	@bash install/build.sh

# FROM=<a release's .tar.gz> makes it out of another one
deb:
	@FROM="$(FROM)" bash install/deb.sh

test-install:
	@bash install/test/run.sh

.PHONY: help setup release ready check package deb test-install
