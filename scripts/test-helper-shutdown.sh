#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# 测试只注入内存中的假驱动，绝不链接真实 AppleSMC。
xcrun clang -I FanitoHelper -x c -c -o "$work/stubs.o" - <<'EOF'
#include "AppleSMC.h"
#include <stdlib.h>
int fanito_smc_open(void) { abort(); }
int fanito_smc_reopen(void) { abort(); }
void fanito_smc_close(void) { abort(); }
int fanito_smc_read(uint32_t key, FanitoSMCValue *value) { abort(); }
int fanito_smc_write(uint32_t key, const FanitoSMCValue *value) { abort(); }
EOF
xcrun swiftc -profile-generate -profile-coverage-mapping \
    -import-objc-header FanitoHelper/AppleSMC.h "$work/stubs.o" \
    FanControlShared/{FanitoHelperProtocol,FanitoService,HelperControlFailure}.swift \
    FanitoHelper/{FanHardwareDriver,FanitoHelperService,OwnCodeSignature}.swift \
    scripts/tests/HelperShutdownTests.swift -o "$work/test"
LLVM_PROFILE_FILE="$work/test.profraw" "$work/test"

# 测试并不启动特权服务，单独统计此进程实际执行的驱动和服务代码。
xcrun llvm-profdata merge -sparse "$work/test.profraw" -o "$work/test.profdata"
xcrun llvm-cov report "$work/test" -instr-profile="$work/test.profdata" \
    FanitoHelper/{FanHardwareDriver,FanitoHelperService}.swift | \
    awk '/\.swift |^TOTAL / { printf "%s  行覆盖率 %s (%d/%d)\n", $1, $10, $8 - $9, $8 }'
