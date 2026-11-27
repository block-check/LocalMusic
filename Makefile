.PHONY: check build test test-unit analyze
check:
	python3 tools/build.py --check
build:
	python3 tools/build.py
test:
	python3 tools/test_all.py
test-unit:
	python3 tools/test_all.py --unit-only
analyze:
	python3 tools/analyze.py
