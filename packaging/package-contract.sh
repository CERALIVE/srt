#!/usr/bin/env bash
set -euo pipefail

# Package metadata and offline release checks. No build or network needed.
readonly EXPECT_CI_VERSION="1.5.7+ceralive.0~ci"
readonly EXPECT_TLS_VERSION="1.5.7"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
builder="${root}/packaging/build-deb.sh"
publish="${root}/.github/workflows/publish-release.yml"
runtime="${root}/.github/workflows/runtime-package.yml"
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

grep -qFx '  SRT_BASE: srt-v1.5.7+ceralive.2' "${root}/.github/workflows/abi.yml" \
	|| fail "ABI baseline must be the shipped srt-v1.5.7+ceralive.2"
grep -qFx "              CERALIVE_SRT_VERSION=${EXPECT_CI_VERSION} packaging/build-deb.sh" "${runtime}" \
	|| fail "runtime-package.yml must build ${EXPECT_CI_VERSION}"
grep -qFx "              packaging/verify-runtime-replacement.sh dist/libsrt1.5-ceralive_${EXPECT_CI_VERSION}_amd64.deb" "${runtime}" \
	|| fail "runtime-package.yml must verify ${EXPECT_CI_VERSION}"
if grep -qE '1\.5\.[56]' "${runtime}"; then
	fail "runtime-package.yml still references a stale release"
fi

bash "${root}/packaging/workflow-contract.sh"
printf 'package-contract: OK (%s / Provides (= %s))\n' "${EXPECT_CI_VERSION}" "${EXPECT_TLS_VERSION}"
