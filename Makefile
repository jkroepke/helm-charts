MAKEFILE_DIR := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))

# Chart(s) to target (glob pattern, e.g. HELM_CHART=kafka)
HELM_CHART ?= *

# Regenerates values.schema.json for every targeted chart whose values.yaml opts in via "# $schema: ./values.schema.json".
.PHONY: helm-schema
helm-schema:
	@found=0; \
	for chart in $(MAKEFILE_DIR)charts/$(HELM_CHART)/; do \
		if grep -q '^# \$$schema: ./values.schema.json' "$${chart}values.yaml" 2>/dev/null; then \
			found=1; \
			helm schema --config $(MAKEFILE_DIR).github/linters/.schema.yaml -f "$${chart}values.yaml" -o "$${chart}values.schema.json" || exit 1; \
		fi; \
	done; \
	if [ "$$found" -eq 0 ]; then echo "No chart matching '$(HELM_CHART)' has a '# \$$schema: ./values.schema.json' header." >&2; exit 1; fi
