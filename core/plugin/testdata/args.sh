#!/bin/sh
# A fake analyzer that shows its arguments: it prints each one on a line of its own
# between brackets, so that an empty argument and one with spaces can be told apart.
# Exits with status 0.
for arg in "$@"; do
	printf '[%s]\n' "$arg"
done
