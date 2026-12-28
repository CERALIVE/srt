<!-- Moved verbatim from AGENTS.md on 2026-10-05 by lean-rules-docs-landing-latam -->

## UPSTREAM-FORK RELATIONSHIP

This is upstream Haivision code. **Keep functional changes minimal** and clearly
marked as CERALIVE additions.

- `srt/CONTRIBUTING.md` is MPLv2.0 upstream — MUST NOT be modified.
- Remote: `origin https://github.com/CERALIVE/srt` — do NOT add a remote pointing
  at `Haivision/srt` or any other fork parent (Rule C). Upstream commits are
  fetched transiently by SHA, never via a retained remote.
- `publish-release.yml` is the only extra executable workflow. It checks the
  Debian artifact and GStreamer replacement on PRs targeting `master` and
  pushes to `master` or `release/**`. The shipped ABI check runs on PRs and
  pushes to `master` or `dev`, independently of the shared `abi.yml`.
- Automatic jobs have read-only repository permissions. Manual dispatch on
  `master` runs both gates. Publication requires both gates, a newer version
  and successful amd64 and arm64 builds. Only the publishing job has write
  access and the apt dispatch token.
- No `.github/dependabot.yml`: adding it would churn upstream's action pins and is
  out of scope for a vendored build-time source.

### Branches

| Branch | Base | Purpose |
|--------|------|---------|
| `master` | Haivision v1.5.7 + CeraLive runtime changes | The maintained CeraLive runtime line and source of released device packages |

`reorderfreeze-1.5.5` is neither a branch nor a tag in CERALIVE/srt or
Haivision/srt; do not use it as a checkout base. The CeraLive line was reset at
`66b3609` to Haivision `1e4c908` and retains only the sanctioned
`SRTO_REORDERFREEZE` patch, not the old BELABOX C-source patches (unconditional
reorder-tolerance freeze, periodic-NAK disable, or the
`iMaxReorderTolerance` TTL override).

### ABI baseline

This branch merges Haivision **v1.5.7** (`899348d`) as a true merge, retaining
`SRTO_REORDERFREEZE = 120` and deterministic socket teardown. It brings upstream
handshake, ACK, DROPREQ, FEC, bonding and sample-tool hardening. The published
package is `1.5.7+ceralive.2`.

`.github/workflows/publish-release.yml` compares proposed builds with the immutable
`srt-v1.5.7+ceralive.2` tag: the latest shipped CeraLive source release. This
tests compatibility against the ABI that device consumers actually received,
without depending on a fork-external or absent ref. Advance this baseline only
after the next CeraLive runtime release is published.

