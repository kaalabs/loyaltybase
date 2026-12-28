# LoyaltyBase Agent Rules

## GitHub Releases

- Always publish GitHub releases as **pre-releases** (`gh release create ... --prerelease`, without `--latest`) so updates roll out through the pre-release update channel only.
- Only publish a GitHub release as a stable (`--latest`) release when the user explicitly requests a stable release.
