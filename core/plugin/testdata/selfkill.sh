#!/bin/sh
# A fake analyzer that dies of a signal: it kills itself with SIGKILL after it wrote
# part of a stream, so it has no exit status of its own.
printf '{"type":"header"'
kill -KILL $$
