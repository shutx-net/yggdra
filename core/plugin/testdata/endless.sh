#!/bin/sh
# A fake analyzer that never stops writing to standard output. Each line is 101
# bytes. It starts no other process, so SIGTERM ends it. It is slower than `yes`, so
# a reader that does not stop it holds tens of megabytes after a second, not
# gigabytes.
line=$(printf '%0100d' 0)
while :; do
	echo "$line"
done
