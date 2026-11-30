.DEFAULT_GOAL := app
CXX ?= c++
CXXFLAGS ?= -O2 -std=c++17
SOURCES = TurboFire.cpp solver.cpp hands.cpp evaluator.cpp omp/HandEvaluator.cpp chance.cpp parallel.cpp
RANGE_FLAGS = -DTURBOFIRE_RANGE_DIR='"$(abspath ../ranges)"'
HEADERS = solver.hpp hands.hpp evaluator.hpp chance.hpp parallel.hpp usage.hpp $(wildcard omp/*.h omp/*.hxx)

../build/solver-worker: $(SOURCES) $(HEADERS)
	mkdir -p ../build
	$(CXX) $(CPPFLAGS) $(RANGE_FLAGS) $(CXXFLAGS) $(SOURCES) $(LDFLAGS) -pthread -o $@

.PHONY: app worker check clean
app:
	$(MAKE) -C .. app

worker: ../build/solver-worker

clean:
	$(MAKE) -C .. clean

check:
	@set -e; binary=$$(mktemp); trap 'rm -f "$$binary"' EXIT; \
	$(CXX) $(CPPFLAGS) $(RANGE_FLAGS) $(CXXFLAGS) test_chance.cpp $(filter-out TurboFire.cpp,$(SOURCES)) $(LDFLAGS) -pthread -o "$$binary"; \
	"$$binary"
