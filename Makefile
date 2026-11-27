.PHONY: check build test
check:
	python3 tools/build.py --check
build:
	python3 tools/build.py
test:
	python3 -m unittest discover -s tests -v
