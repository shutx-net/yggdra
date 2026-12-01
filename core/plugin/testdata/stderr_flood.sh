#!/bin/sh
# A fake analyzer that writes a great deal to standard error before it writes its
# stream. Standard error gets exactly 1 MiB (1,048,576 bytes): the word START, then
# letters e, then the word END. Then it writes the file named by its first argument
# to standard output, and exits with status 0.
#
# The core must read standard error while it waits: a pipe holds only 64 KiB, so an
# analyzer that is not read blocks on its first megabyte and never gets to the stream.
{
	printf 'START'
	head -c 1048568 /dev/zero | tr '\0' e
	printf 'END'
} >&2
cat "$1"
