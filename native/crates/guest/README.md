# SnakeBridge guest SDK

Language conversion and staged foreign-resource handlers for the Snakepit guest SDK.
The linked owned/3 handler accepts one authenticated immutable SessionContext,
one live scope and at most 32 objects. Its typed input/output conversions share
cumulative direction budgets; generated adapters use native binary32 rounding.

The default public dependency closure excludes observer, compiler and custody
packages. The optional `tls` feature selects the neutral SDK's concrete TLS
transport. Application address and certificate identity are separate approved
installation inputs. No host-selected foreign callback is read from the wire.

CleanupResult records language cleanup, not native cessation. Finalization runs
before publication; abort and terminal close retain failed cleanup debt. Commit
only publishes staged table entries. One SDK process serves one session; a fresh
session requires a fresh process even after complete cleanup.
