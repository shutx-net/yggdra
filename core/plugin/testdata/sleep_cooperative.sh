#!/bin/sh
# A fake analyzer that is slow but stops when it is asked to, as the Go analyzer
# does. It starts `sleep 30` in the background, which holds the pipes of the core
# open, and waits for it. On SIGTERM it stops that process, as the analyzer stops
# the go commands it started, and exits with status 1.
sleep 30 &
child=$!
trap 'kill "$child" 2>/dev/null; exit 1' TERM
wait "$child"
