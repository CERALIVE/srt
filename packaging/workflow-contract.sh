#!/usr/bin/env bash
set -euo pipefail

# Replay the workflow shell blocks offline. No package install or ABI build.
workflows="$(cd "$(dirname "$0")/../.github/workflows" && pwd)"
step() {
	awk -v name="$1" '
		/^[ ]*- name: / { selected = ($0 ~ ("- name: " name "$")) }
		body && NF && match($0, /[^ ]/) <= indent { exit }
		body { print substr($0, indent + 1); next }
		selected && /run: \|$/ { indent = index($0, "run:") + 1; body = 1 }
		END { if (!body) exit 1 }
	' "${workflows}/publish-release.yml"
}
verify=$(step 'Verify package contract')
compare=$(step abi-check)
[[ $compare == 'sudo apt install '*$'\n'* ]]
compare=${compare#*$'\n'}
final=$(step 'Final result')
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
export TMPDIR="$scratch" CERALIVE_SRT_VERSION=1.5.7+ceralive.3
failures=0
check() {
	if [[ $2 != "$3" ]]; then
		printf 'FAIL %s: expected %s, got %s\n' "$1" "$2" "$3" >&2
		failures=$((failures + 1))
	else
		printf 'PASS %s\n' "$1"
	fi
}

# Replay only the manual package step's inner shell, without runner errexit.
build=$(step 'Build Debian runtime package')
[[ $build == *"bash -lc '"* && $build == *"'" ]]
inner=${build#*"bash -lc '"}
inner=${inner%"'"}
build_case() {
	local rc=0
	builder_status=$1 stats_status=$2 bash -c '
		apt-get() { :; }
		ccache() {
			if [[ $1 == --show-stats ]]; then
				echo stats
				return "$stats_status"
			fi
		}
		function packaging/build-deb.sh { echo build; return "$builder_status"; }
	'"$inner" >log 2>&1 || rc=$?
	check "build $1 stats $2 exit" "$3" "$rc"
	check "build $1 stats $2 ran" $'build\nstats' "$(<log)"
}
build_case 0 0 0
build_case 42 0 42
build_case 0 37 37
build_case 42 37 42

dpkg-deb() {
	[[ $2 == "dist/libsrt1.5-ceralive_${CERALIVE_SRT_VERSION}_${DEB_ARCH}.deb" ]] || return 90
	[[ $1 == -x ]] || return 0
	local lib
	lib="$3/usr/lib/$(dpkg-architecture -a "$DEB_ARCH" -qDEB_HOST_MULTIARCH)"
	mkdir -p "$3/usr/bin" "$lib"
	ln -s libsrt.so.1.5 "$lib/libsrt-gnutls.so.1.5"
	touch "$3/usr/bin/srt-live-transmit"
	chmod +x "$3/usr/bin/srt-live-transmit"
}
objdump() {
	[[ $1 == -p && $2 == */usr/bin/srt-live-transmit ]] || return 91
	printf '%s\n' "${inspection?}"
	return "${inspector_status:?}"
}
export -f dpkg-deb objdump
package_case() {
	local rc=0
	inspection=$2 inspector_status=${3:-0} bash -e -c "$verify" >log 2>&1 || rc=$?
	if [[ $1 == clean ]]; then
		check "$DEB_ARCH $1" 0 "$rc"
	else
		check "$DEB_ARCH $1 refused" 1 "$rc"
	fi
}
export DEB_ARCH
for DEB_ARCH in amd64 arm64; do
	srt='  NEEDED               libsrt.so.1.5'
	package_case clean "$srt"$'\n  NEEDED libc.so.6'
	package_case missing '  NEEDED libc.so.6'
	package_case wrong-soname "${srt}.1"
	package_case ssl "$srt"$'\n  NEEDED libssl.so.3'
	package_case crypto "$srt"$'\n  NEEDED libcrypto.so'
	package_case absolute "$srt"$'\n  NEEDED /opt/lib/libssl.so.3'
	package_case partial "$srt" 42
done

abi-compliance-checker() {
	mkdir -p compat_reports/sub
	case "${layout:?}" in
		none) ;;
		multiple) touch compat_reports/-first.html compat_reports/sub/second.html ;;
		spaces) echo report >'compat_reports/sub/a report.html' ;;
		*) echo report >compat_reports/sub/report.html ;;
	esac
	return "${checker_status:?}"
}
find() {
	command find "$@"
	if [[ ${layout:?} == interrupted ]]; then return 37; fi
}
export -f abi-compliance-checker find
touch libsrt-base.dump libsrt-pr.dump
unset RES
abi_case() {
	local rc=0 dir="$scratch/$1-$2"
	mkdir "$dir"
	cp libsrt-*.dump "$dir/"
	cd "$dir"
	export GITHUB_ENV="$dir/github env"
	layout=$1 checker_status=$2 bash -e -c "$compare" >log 2>&1 || rc=$?
	if [[ $1 == none || $1 == multiple || $1 == interrupted ]]; then
		check "ABI $1 refused" 1 "$((rc != 0))"
		return
	fi
	check "ABI $1/$2 ready for upload" 0 "$rc"
	check "ABI $1/$2 report" report "$(<compat_reports/compat_report.html)"
	rc=0
	if [[ -f $GITHUB_ENV ]]; then
		env "$(<"$GITHUB_ENV")" bash -e -c "$final" >result 2>&1 || rc=$?
	else
		bash -e -c "$final" >result 2>&1 || rc=$?
	fi
	check "ABI $1/$2 final status" "$2" "$rc"
	check "ABI $1/$2 status message" "Final result: $2" "$(<result)"
}
for status in 0 1 42; do
	abi_case normal "$status"
done
abi_case spaces 0
abi_case none 0
abi_case multiple 0
abi_case interrupted 0
(( failures == 0 ))
