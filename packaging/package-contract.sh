#!/usr/bin/env bash
set -euo pipefail

# Package metadata and offline release checks. No build or network needed.
readonly EXPECT_CI_VERSION="1.5.7+ceralive.0~ci"
readonly EXPECT_TLS_VERSION="1.5.7"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
builder="${root}/packaging/build-deb.sh"
publish="${root}/.github/workflows/publish-release.yml"
guard="${root}/packaging/check-release-version.sh"

fail() { printf 'package-contract: FAIL: %s\n' "$1" >&2; exit 1; }

bash -n "${builder}"

# --- Single-fork build invariant (GnuTLS, shared, bundled apps) -------------
grep -q 'USE_ENCLIB=gnutls' "${builder}"     || fail "build-deb.sh must set USE_ENCLIB=gnutls"
grep -q 'ENABLE_APPS=ON' "${builder}"        || fail "build-deb.sh must set ENABLE_APPS=ON"
grep -q 'ENABLE_STATIC=OFF' "${builder}"     || fail "build-deb.sh must set ENABLE_STATIC=OFF"
grep -q 'libsrt-gnutls.so.1.5' "${builder}"  || fail "build-deb.sh must ship libsrt-gnutls.so.1.5 alias"

# --- Runtime SONAME present (libsrt.so.1.5) ---------------------------------
grep -qF 'libsrt.so.1.5' "${builder}"        || fail "build-deb.sh must reference the libsrt.so.1.5 runtime SONAME"

# Invalid architecture prevents a real build even if the default returns.
if message=$(env -u CERALIVE_SRT_VERSION DEB_ARCH=invalid bash "${builder}" 2>&1) ||
	[[ ${message} != *'CERALIVE_SRT_VERSION is required'* ]]; then
	fail "build-deb.sh must reject a missing version before build setup: ${message}"
fi

# --- Provides/Conflicts/Replaces for BOTH Debian TLS-flavor packages --------
grep -qF "Provides: libsrt1.5-gnutls (= ${EXPECT_TLS_VERSION}), libsrt1.5-openssl (= ${EXPECT_TLS_VERSION})" "${builder}" \
	|| fail "build-deb.sh Provides must declare both TLS flavors at (= ${EXPECT_TLS_VERSION})"
grep -qF 'Conflicts: libsrt1.5-gnutls, libsrt1.5-openssl' "${builder}" \
	|| fail "build-deb.sh Conflicts must name both TLS flavors"
grep -qF 'Replaces: libsrt1.5-gnutls, libsrt1.5-openssl' "${builder}" \
	|| fail "build-deb.sh Replaces must name both TLS flavors"

# --- A dispatch must supply a new release, never a suggested version. ---
if grep -qE '^[[:space:]]*default:|1\.5\.[56]' "${publish}"; then
	fail "publish-release.yml must not suggest a default or reference stale releases"
fi
grep -qFx '        required: true' "${publish}" || fail "version must be required"
grep -qFx '    needs: version' "${publish}" || fail "build must wait for version validation"
grep -qFx '          fetch-depth: 0' "${publish}" || fail "release check needs all tags"
grep -qFx "        run: git tag --list \"srt-v*\" | bash packaging/check-release-version.sh \"\$CERALIVE_SRT_VERSION\"" "${publish}" \
	|| fail "release workflow must check the submitted version against srt-v tags"

tags=$'srt-v1.5.7+ceralive.2\nsrt-v1.5.6+ceralive.1'
for version in 1.5.6+ceralive.1 1.5.7+ceralive.2 '' '1.5.7+ceralive.3 bad'; do
	if bash "${guard}" "${version}" <<<"${tags}" 2>/dev/null; then
		fail "accepted invalid or old release: ${version}"
	fi
done
bash "${guard}" 1.5.7+ceralive.3 <<<"${tags}" || fail "rejected next release"
if bash "${guard}" 1.5.7+ceralive.9 <<<"${tags}"$'\nsrt-v1.5.7+ceralive.10' 2>/dev/null; then
	fail "release ordering must handle double-digit revisions"
fi
if bash "${guard}" 1.5.7+ceralive.3 </dev/null 2>/dev/null; then
	fail "accepted release without tag history"
fi
if bash "${guard}" 1.5.7+ceralive.3 <<<"${tags}"$'\nsrt-vbroken' 2>/dev/null; then
	fail "accepted release with malformed tag history"
fi

grep -qFx '  SRT_BASE: srt-v1.5.7+ceralive.2' "${publish}" \
	|| fail "ABI baseline must be the shipped srt-v1.5.7+ceralive.2"
grep -qFx "              CERALIVE_SRT_VERSION=${EXPECT_CI_VERSION} packaging/build-deb.sh" "${publish}" \
	|| fail "publish-release.yml must build ${EXPECT_CI_VERSION}"
grep -qFx "              packaging/verify-runtime-replacement.sh dist/libsrt1.5-ceralive_${EXPECT_CI_VERSION}_amd64.deb" "${publish}" \
	|| fail "publish-release.yml must verify ${EXPECT_CI_VERSION}"

python3 -I "${root}/packaging/workflow-events.py"
bash "${root}/packaging/workflow-contract.sh"

# Exercise the installed-package gate against a private dpkg status database.
db=$(mktemp -d)
trap 'rm -rf -- "$db"' EXIT
export DPKG_ADMINDIR="$db"
touch "$db/runtime.deb"
apt-get() { :; }
ldconfig() { echo 'libsrt.so.1.5'; }
ldd() { echo 'libsrt-gnutls.so.1.5 libsrt.so.1.5'; }
srt-live-transmit() { exit 90; }
export -f apt-get ldconfig ldd srt-live-transmit
record() {
	printf 'Package: %s\nStatus: %s\nArchitecture: amd64\nVersion: 1.5.7\nMaintainer: Test <test@example.org>\nDescription: fixture\n\n' "$1" "$2"
}
replacement() {
	local rc=0
	bash "$root/packaging/verify-runtime-replacement.sh" "$db/runtime.deb" >"$db/log" 2>&1 || rc=$?
	[[ $rc == "$2" ]] || fail "$1: expected $2, got $rc: $(<"$db/log")"
}
record libsrt1.5-ceralive 'install ok installed' >"$db/status"
replacement absent 0
for rival in libsrt1.5-gnutls libsrt1.5-openssl; do
	for state in 'deinstall ok config-files' 'purge ok not-installed' 'install ok installed' 'hold ok installed' 'install ok unpacked'; do
		{
			record libsrt1.5-ceralive 'install ok installed'
			record "$rival" "$state"
		} >"$db/status"
		case $state in
			deinstall*|purge*) replacement "$rival $state" 0 ;;
			*) replacement "$rival $state" 1 ;;
		esac
	done
done
record libsrt1.5-ceralive 'deinstall ok config-files' >"$db/status"
replacement 'removed provider' 1
record libsrt1.5-ceralive 'install ok installed' >"$db/status"
dpkg-query() {
	command dpkg-query "$@"
	if [[ ${fault:?} == malformed ]]; then echo 'truncated'; else return 42; fi
}
export -f dpkg-query
fault=malformed replacement 'malformed query row' 1
fault=interrupted replacement 'interrupted query after valid output' 42
printf 'package-contract: OK (%s / Provides (= %s))\n' "${EXPECT_CI_VERSION}" "${EXPECT_TLS_VERSION}"
