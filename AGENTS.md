# LoyaltyBase Agent Rules

## Versioning

- When asked to bump the version, carefully evaluate the actual type and impact of the changes since the previous release before choosing between a **major** (`X.0.0`), **minor** (`X.Y.0`), or **patch / point** (`X.Y.Z`) bump:
  - **Major (`major`)**: Breaking changes, schema/protocol incompatibilities, or major platform/architecture overhauls.
  - **Minor (`minor`)**: Meaningful new user-facing features or capabilities that remain backwards-compatible.
  - **Patch / Point (`patch`)**: Bug fixes, polish, small UI tweaks, minor additions, or internal refactors with limited user-facing scope.

## GitHub Releases

- Always publish GitHub releases as **pre-releases** (`gh release create ... --prerelease`, without `--latest`) so updates roll out through the pre-release update channel only.
- Only publish a GitHub release as a stable (`--latest`) release when the user explicitly requests a stable release.
