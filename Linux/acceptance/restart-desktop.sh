#!/bin/bash
# Brings the acceptance desktop up via start-desktop.sh, with the fake CLIs first on PATH and FAKE_LOG
# set, so the engine's question sessions spawn the fakes. Kept beside start-desktop.sh (it used to live
# in /tmp, which a VM rebuild wipes). Run it backgrounded; it appends "done" to desktop-restart.log.
cd ~/workspace/allinoneime-linux-port/Linux/acceptance
export PATH="$PWD/fake-bin:$PATH" FAKE_LOG="$PWD/fake-log"
bash start-desktop.sh > desktop-restart.log 2>&1
echo done >> desktop-restart.log
