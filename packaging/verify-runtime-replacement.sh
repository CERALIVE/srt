#!/usr/bin/env bash
set -euo pipefail

deb="$(readlink -f "${1:?usage: verify-runtime-replacement.sh <libsrt1.5-ceralive.deb>}")"
[[ -f "${deb}" ]] || { printf 'package not found: %s\n' "${deb}" >&2; exit 2; }

apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
	dpkg-dev gstreamer1.0-plugins-bad
plugin="/usr/lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)/gstreamer-1.0/libgstsrt.so"
apt-get install -y -qq "${deb}"
apt-get check
# Query the family once: the installed provider must match, so a failed
# query is never evidence that a rival is absent. Package omits :arch.
packages=$(dpkg-query -W -f='${Package}\t${db:Status-Status}\t${Version}\n' 'libsrt1.5-*')
awk -F '\t' '
	NF != 3 || $1 == "" || $2 == "" { print "Invalid dpkg status row" > "/dev/stderr"; failed = 1 }
	$1 == "libsrt1.5-ceralive" && $2 == "installed" && $3 != "" { print $1, $3; installed = 1 }
	($1 == "libsrt1.5-gnutls" || $1 == "libsrt1.5-openssl") &&
	$2 != "not-installed" && $2 != "config-files" {
		print "Conflicting runtime:", $1, $2 > "/dev/stderr"
		failed = 1
	}
	END {
		if (!installed) print "Missing installed libsrt1.5-ceralive" > "/dev/stderr"
		if (failed || !installed) exit 1
	}
' <<<"$packages"
ldd "${plugin}" | grep -F 'libsrt-gnutls.so.1.5'
ldconfig -p | grep -E 'libsrt(-gnutls)?\.so\.1\.5'

# The bundled SRT tools must resolve the SAME forked libsrt.so.1.5 and pull in no
# second TLS flavor (no OpenSSL): they share the one CeraLive GnuTLS runtime.
tool="$(command -v srt-live-transmit)"
ldd "${tool}" | grep -F 'libsrt.so.1.5'
! ldd "${tool}" | grep -qE 'lib(ssl|crypto)\.so'
