# Source composition

| Project | Responsibility |
|---|---|
| core/snakebridge_runtime | Context, semantic invocation, lowering and result checks over Snakepit Core |
| tools/snakebridge_env | Explicit interpreter resolution and environment evidence |
| core/snakebridge_compiler | Pure deterministic generation |
| tools/snakebridge_observer | Trusted inspection and publishing generated files |
| apps/snakebridge_direct | Linked deployment preparation and client API over Snakepit Direct |
| apps/snakebridge | Full composition with Snakepit and Direct |

Use one checkout per dependency. The root coordinates development. Keep Observer and Compiler outside the deployed guest and generated application. See [Direct](direct.md) and the [source checks](contract_development.md).

Install python/ and the sibling snakepit/python/ in the selected environment. The Python handler imports the neutral Pit SDK. Link native/crates/guest and the neutral Pit SDK into the consumer executable. Keep native/crates/observer separate. Ship approved exports, their digests, executable and matching workload inputs together. An isolated package consumer requires separate release evidence.
