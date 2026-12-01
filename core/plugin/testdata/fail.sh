#!/bin/sh
# A fake analyzer that fails: it writes half a line to standard output and a message
# to standard error, and exits with status 3.
printf 'partial line'
echo 'go-analyzer: boom' >&2
exit 3
