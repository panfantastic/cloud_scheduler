# Installs and looks after the instance scheduler on this server. All the work is in
# scheduler.sh. Run "make" to see what there is.

RUN = @bash ./scheduler.sh

help: ; $(RUN) help

install upgrade rollback: ; $(RUN) $@
start stop restart status logs check: ; $(RUN) $@
backup backups: ; $(RUN) $@
# make restore FROM=<the name of a backup>
restore: ; $(RUN) $@

.PHONY: help install upgrade rollback start stop restart status logs check backup backups restore
