#!/bin/sh
# A fake analyzer that ignores SIGTERM. A signal that is ignored when a program
# starts stays ignored in the program that replaces the shell, so `exec sleep 30`
# is a process that only SIGKILL stops, and no child outlives it.
trap '' TERM
exec sleep 30
