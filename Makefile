# To make a release and try it. On the server, the release has a Makefile of its own.

help:
	@echo "make release       runs every check and test, then packs a release for a Debian server"
	@echo "make package       only packs it"
	@echo "make test-install  tries the last one in throwaway Debian 12 and 13 machines"
	@echo
	@echo "The guide is docs/install.md. To work on the app, see README.md."

release: ready check package

# Before the tests, which take minutes
ready:
	@bin/check-release-tools

check:
	mix check

package:
	@bash install/build.sh

test-install:
	@bash install/test/run.sh

.PHONY: help release ready check package test-install
