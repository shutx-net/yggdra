#!/bin/sh
# A fake analyzer that succeeds: it writes the file named by its first argument to
# standard output, exactly as it is, and exits with status 0.
cat "$1"
