# Ordinary two-product consumer

This is a verification consumer, not a production component or Weld root. It depends on the final `snakepit` and `snakebridge` product identities together. Default mode uses ordinary versioned Hex dependencies. The detached path runner explicitly selects candidate product paths; its Pit path override substitutes that source coordinate and does not qualify Hex resolution.

`scripts/check_consumer.sh` copies real full Weld projections and this fixture to a fresh location, then adds the common runtime acceptance fixtures. `scripts/check_hex_consumer.sh` instead installs both exact candidate archives from an explicitly trusted signed registry, retains their hashes and lockfile, and runs the same actual public-call checks. Both scripts clear inherited Mix code/build paths. Installed Python assets are resolved through actual owning applications, with no source-checkout fallback.

Assertions cover application identities, the absence of private/tooling dependencies, disjoint product module ownership, one Pit contract copy and Bridge guest assets. These checks supplement the generated/direct/pool/gRPC flows; they do not replace them. Neither consumer mode ran in the authoring environment because the native and live-gRPC prerequisites were unavailable.
