#!/usr/bin/env bash
# Compiles pam_stew.so, the PAM module for sudo approval, for arm64 and x86_64. It does not sign.
#
#   scripts/build-pam.sh --out PATH
#
# sudo loads the module as root, so it builds with every warning as an error, stack
# protection and fortified string calls.
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
out=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out="$2"; shift ;;
    -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "build-pam: unknown option: $1" >&2; exit 64 ;;
  esac
  shift
done
[[ -n "$out" ]] || { echo "build-pam: --out is required" >&2; exit 64; }
mkdir -p "$(dirname "$out")"

pam="$project_root/pam"
xcrun clang -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 -dynamiclib \
  -O2 -std=c11 -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wno-sign-conversion -Werror \
  -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fvisibility=hidden \
  -I "$pam/include" \
  "$pam/pam_stew.c" "$pam/stew_sudo.c" "$pam/stew_sudo_socket.c" \
  -lpam -framework Security -framework CoreFoundation \
  -install_name "/usr/local/lib/pam/pam_stew.so" \
  -o "$out"
echo "$out"
