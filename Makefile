# 명령 설명은 CLAUDE.md 「Commands」.
.PHONY: check check-quick

# 기준 검증: 빠른 확인 뒤 Swift 시험 묶음을 하나씩 따로 돌린다(실제 창이 뜨고 오래 걸림).
# HEICCPUExporterTests는 로컬에서 돌지 않아 뺀다.
check: check-quick
	python3 scripts/verify_mac.py $$(python3 -c "import sys; sys.path.insert(0, 'scripts'); import verify_mac as v; print(' '.join('--suite ' + s for s in v.native_suites() if s != 'HEICCPUExporterTests'))")

# 빠른 확인: 빌드만 하고 파이썬 시험을 돌린다(창이 뜨지 않음).
check-quick:
	./scripts/test.sh --build-only
	python3 -m unittest discover -s Tests/PortableProjectTests
	python3 -m unittest discover -s Tests/VerificationRunnerTests
	python3 -m unittest discover -s Tests/PackagingTests
