SHELL := /bin/bash
.SHELLFLAGS := -o pipefail -c
PYTHON := python3
SWIFT := swift

.PHONY: bootstrap verification-self-test lint architecture-check test integration-test cli-smoke-test presentation-test mutation-lock-test ui-test snapshot-preflight snapshot-baseline performance-matrix compatibility-matrix e2e e2e-host-package benchmark diagnostic-test packaging-config-test verify verify-ci package-local-check release-check build-debug build-release app-bundle dmg

bootstrap:
	$(PYTHON) scripts/check_runner.py --requirement V01-BOOTSTRAP-PREFLIGHT --name bootstrap -- $(PYTHON) scripts/bootstrap.py

verification-self-test:
	$(PYTHON) scripts/check_runner.py --requirement V01-VERIFICATION-HARNESS --name verification-harness -- bash -o pipefail -c '$(PYTHON) scripts/test_verification_support.py && $(PYTHON) scripts/test_privacy_source_contract.py && $(PYTHON) scripts/test_compatibility_matrix.py && $(PYTHON) scripts/test_external_release_evidence.py && $(PYTHON) scripts/test_e2e_host_packaging.py'

lint:
	$(PYTHON) scripts/check_runner.py --requirement V02-STATIC-FOUNDATION --name lint -- $(PYTHON) scripts/lint.py

architecture-check:
	$(PYTHON) scripts/check_runner.py --requirement V02-ARCHITECTURE-PROBE --name architecture -- $(PYTHON) scripts/architecture_check.py --self-test

test:
	$(PYTHON) scripts/check_runner.py --requirement V03 --name unit-property-coverage -- $(PYTHON) scripts/test_with_coverage.py

integration-test:
	$(PYTHON) scripts/integration_runner.py

cli-smoke-test:
	$(PYTHON) scripts/check_runner.py --requirement V04-I06-CLI-SAFE-PREFLIGHT --name cli-safe-commands -- $(PYTHON) scripts/cli_smoke_test.py

presentation-test:
	$(PYTHON) scripts/check_runner.py --requirement V04-I03-PRESENTATION-REVISION --name preview-revision -- $(SWIFT) test -Xswiftc -warnings-as-errors --filter LayoutEditorModelTests

packaging-config-test:
	$(PYTHON) scripts/check_runner.py --requirement V04-I08-UPDATE-CONFIG-PREFLIGHT --name update-config-preflight -- $(PYTHON) scripts/test_packaging_config.py

mutation-lock-test:
	$(PYTHON) scripts/check_runner.py --requirement V08-MUTATION-LOCK-PROCESS --name mutation-lock-process -- $(PYTHON) scripts/mutation_lock_process_test.py

ui-test:
	$(PYTHON) scripts/check_runner.py --requirement V06 --name native-ui -- $(PYTHON) scripts/ui_test.py

snapshot-preflight:
	$(PYTHON) scripts/check_runner.py --requirement V06-OFFSCREEN-SNAPSHOT-PREFLIGHT --name ui-snapshot-preflight -- $(PYTHON) scripts/ui_test.py --snapshots-only

snapshot-baseline:
	$(PYTHON) scripts/check_runner.py --requirement V06-LOCAL-SNAPSHOT-BASELINE --name snapshot-baseline -- $(PYTHON) scripts/snapshot_baseline.py

performance-matrix:
	$(PYTHON) scripts/check_runner.py --requirement M7-LOCAL-PERFORMANCE-MATRIX-PREFLIGHT --name performance-matrix -- bash -o pipefail -c '$(PYTHON) scripts/test_performance_matrix.py && $(PYTHON) scripts/performance_matrix.py --self-test'

compatibility-matrix:
	$(PYTHON) scripts/check_runner.py --requirement V08-OS-COMPATIBILITY-MATRIX --name compatibility-matrix -- $(PYTHON) scripts/compatibility_matrix.py

e2e:
	$(PYTHON) scripts/check_runner.py --requirement V05 --name cross-app-e2e -- $(PYTHON) scripts/e2e.py

e2e-host-package:
	$(PYTHON) scripts/check_runner.py --requirement V05-TEST-HOST-PACKAGE --name e2e-test-host-package -- $(PYTHON) scripts/package_e2e_host.py

benchmark:
	$(PYTHON) scripts/check_runner.py --requirement V07 --name performance-benchmark -- $(PYTHON) scripts/benchmark.py

diagnostic-test:
	$(PYTHON) scripts/check_runner.py --requirement V08-THREAD-SANITIZER --name thread-sanitizer -- $(SWIFT) test --sanitize=thread -Xswiftc -warnings-as-errors

verify:
	$(PYTHON) scripts/verify.py

verify-ci:
	$(PYTHON) scripts/verify.py --ci

release-check:
	$(PYTHON) scripts/check_runner.py --requirement V09-MATERIALS-PREFLIGHT --name release-materials -- $(PYTHON) scripts/release_check.py

package-local-check:
	$(PYTHON) scripts/check_runner.py --requirement V09-LOCAL-PACKAGE --name release-local-artifacts -- $(PYTHON) scripts/release_check.py --local-only

build-debug:
	$(PYTHON) scripts/check_runner.py --requirement V02-DEBUG-BUILD --name debug-build -- $(SWIFT) build --build-tests -Xswiftc -warnings-as-errors

build-release:
	$(PYTHON) scripts/check_runner.py --requirement V02-RELEASE-BUILD --name release-build -- $(SWIFT) build -c release -Xswiftc -warnings-as-errors

app-bundle:
	$(PYTHON) scripts/package_app.py

dmg: app-bundle
	$(PYTHON) scripts/package_dmg.py
