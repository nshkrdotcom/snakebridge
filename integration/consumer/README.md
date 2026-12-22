# Mixed-root consumer

Development check for package composition. Run the [live consumer](../../guides/contract_development.md) separately to verify guest execution.

Resolve all four public roots in one dependency graph. The sibling source
fixture shares this ownership case. For release, supply a signed loopback
registry, its public key and a directory containing the candidate archives to
`scripts/check_hex_consumer.sh`. Compare all resolved Snake archive bytes,
module owners and guest asset origins. No publication automation is implied.
