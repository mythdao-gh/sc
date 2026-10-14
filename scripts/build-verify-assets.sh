#!/bin/bash
# Captures the exact standard-json input forge would submit for verification and
# writes it to public/token-verify.json for the browser Sourcify flow.
# Requires forge build to have run at least once.
set -euo pipefail
cd "$(dirname "$0")/.."

forge build >/dev/null 2>&1 || forge build

# The dummy address only affects nothing in the std-json payload.
STD_JSON=$(forge verify-contract --show-standard-json-input \
  0x0000000000000000000000000000000000000001 src/Token.sol:Token)

node -e '
  const fs = require("fs");
  const stdJson = JSON.parse(process.argv[1]);
  fs.mkdirSync("public", { recursive: true });
  fs.writeFileSync(
    "public/token-verify.json",
    JSON.stringify(stdJson, null, 2),
  );
  console.log(`Wrote public/token-verify.json (${Object.keys(stdJson.sources ?? {}).length} sources)`);
' "$STD_JSON"
