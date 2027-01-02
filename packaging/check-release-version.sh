#!/usr/bin/env bash
set -euo pipefail

# Read the complete srt-v tag list on stdin. Git's lexical order is not
# Debian version order, so the candidate must beat every published revision.
candidate="${1:?Debian release version is required}"
format='^[0-9]+\.[0-9]+\.[0-9]+\+ceralive\.[0-9]+$'
if [[ ! ${candidate} =~ ${format} ]]; then
	echo 'Expected a release version of the form X.Y.Z+ceralive.N' >&2
	exit 1
fi

found=false
while IFS= read -r tag || [[ -n ${tag} ]]; do
	version=${tag#srt-v}
	if [[ ${tag} != srt-v* || ! ${version} =~ ${format} ]]; then
		echo 'Invalid srt-v release tag' >&2
		exit 1
	fi
	if ! dpkg --compare-versions "${candidate}" gt "${version}"; then
		echo "Release version must be newer than ${version}" >&2
		exit 1
	fi
	found=true
done
if [[ ${found} == false ]]; then
	echo 'No srt-v release tags found' >&2
	exit 1
fi
