#!/bin/sh
set -eu
grep -Fq 'A point along a route.' "$1"
grep -Fq 'Height above sea level in meters.' "$1"
