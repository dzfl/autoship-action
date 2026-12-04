#!/usr/bin/env bash
# Sourced by check.sh and next.sh. Label names go into URLs, and may contain spaces or non-ASCII characters.
urlencode() { # <text>: percent-encode every byte that is not unreserved
  local LC_ALL=C s=$1 out="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c=${s:i:1}
    case $c in [a-zA-Z0-9._~-]) out+=$c ;; *) printf -v c '%%%02X' "'$c"; out+=$c ;; esac
  done
  printf '%s' "$out"
}
