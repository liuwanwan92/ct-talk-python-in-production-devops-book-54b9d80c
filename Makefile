.PHONY: check test validate

check:
	@bash tests/run-all.sh

test: check
validate: check

# Run a single module: make check-proxy_chain
check-%:
	@bash tests/test_$*.sh
