JAVA               ?= java
TLA2TOOLS_JAR      ?= $(HOME)/.local/opt/tla-toolbox/1.8.0/toolbox/tla2tools.jar
COMMUNITY_MODULES  ?= $(HOME)/.local/opt/tla-toolbox/CommunityModules/modules
TLA_FLAGS          ?= -XX:+UseParallelGC
TLC_FLAGS          ?=

TLA_CP := $(TLA2TOOLS_JAR):$(COMMUNITY_MODULES)
TLC = $(JAVA) $(TLA_FLAGS) -cp "$(TLA_CP)" tlc2.TLC $(TLC_FLAGS)

EXPECTED_FAILURES := $(sort $(basename $(wildcard *ExpectedFailure.cfg)))
MODELS := $(sort $(filter-out $(EXPECTED_FAILURES),\
  $(basename $(wildcard MC*.cfg))))

.PHONY: all check check-all check-expected-failures $(MODELS) $(EXPECTED_FAILURES) clean

all: check-all

check-all: check check-expected-failures

check: $(MODELS)

check-expected-failures: $(EXPECTED_FAILURES)

$(MODELS):
	@echo "=== $@ (must pass) ==="
	@$(TLC) -config $@.cfg $@.tla
	@echo

$(EXPECTED_FAILURES):
	@mkdir -p states
	@echo "=== $@ (must produce its deliberate invariant witness) ==="
	@$(TLC) -config $@.cfg $@.tla >states/$@.log 2>&1; status=$$?; \
	if [ $$status -ne 12 ]; then \
	  cat states/$@.log; \
	  echo "Expected TLC invariant-violation status 12, got $$status"; \
	  exit 1; \
	fi
	@if ! grep -Eq 'Error: Invariant [A-Za-z0-9_]+ is violated\.' states/$@.log; then \
	  cat states/$@.log; \
	  echo "Expected a deliberate invariant violation, not a spec/tool error"; \
	  exit 1; \
	fi
	@grep -E 'Error: Invariant [A-Za-z0-9_]+ is violated\.' states/$@.log

clean:
	rm -rf *_TTrace_*.tla *_TTrace_*.bin states
