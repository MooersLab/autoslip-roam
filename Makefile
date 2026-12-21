# Makefile for autoslip-roam
# Build, test, and install the package and documentation

# ==============================================================================
# Configuration
# ==============================================================================

# Emacs executable
EMACS ?= emacs

# Package files
PACKAGE = autoslip-roam.el
OPTIONAL_FILES = autoslip-roam-nav.el autoslip-roam-html.el \
  autoslip-subtree-notes-generator.el
PACKAGE_FILES = $(PACKAGE) $(OPTIONAL_FILES)

# Test files, one for each package file
TEST_FILE = test-autoslip-roam.el
TEST_FILES = $(addprefix test-,$(PACKAGE_FILES))

# Files that the linter and the formatter read
DEV_FILE = dev/checks.el
LISP_FILES = $(PACKAGE_FILES) $(TEST_FILES) $(DEV_FILE)

# Documentation
TEXI_FILE = autoslip-roam.texi
INFO_FILE = autoslip-roam.info

# Installation directories
PREFIX ?= /usr/local
INFODIR ?= $(PREFIX)/share/info
LISPDIR ?= $(PREFIX)/share/emacs/site-lisp/autoslip-roam

# User-specific installation (no sudo required)
USER_EMACS_DIR ?= $(HOME)/.emacs.d
USER_INFODIR ?= $(USER_EMACS_DIR)/info
USER_LISPDIR ?= $(USER_EMACS_DIR)/site-lisp/autoslip-roam

# Custom package directories for dependencies
CUSTOM_PACKAGE_DIR = ~/e30fewpackages/elpa
STANDARD_PACKAGE_DIR = ~/.emacs.d/elpa
# straight.el build directory. Packages here have unversioned directory names.
STRAIGHT_BUILD_DIR ?= $(HOME)/minimal-emacs.d/var/straight/build

# ==============================================================================
# Auto-detect Dependencies
# ==============================================================================

# find-dep: look for package $(1) in the straight build directory first,
# then for a versioned directory (for example org-roam-2.2.2) in the elpa
# directories.
find-dep = $(firstword $(wildcard $(STRAIGHT_BUILD_DIR)/$(1)) \
  $(shell find $(CUSTOM_PACKAGE_DIR) $(STANDARD_PACKAGE_DIR) -maxdepth 1 -type d -name "$(1)-[0-9]*" 2>/dev/null | head -1))

ORG_ROAM_PATH := $(call find-dep,org-roam)
EMACSQL_PATH := $(call find-dep,emacsql)
MAGIT_SECTION_PATH := $(call find-dep,magit-section)
DASH_PATH := $(call find-dep,dash)
S_PATH := $(call find-dep,s)
F_PATH := $(call find-dep,f)
COMPAT_PATH := $(call find-dep,compat)
COND_LET_PATH := $(call find-dep,cond-let)
LLAMA_PATH := $(call find-dep,llama)
SEQ_PATH := $(call find-dep,seq)
# With straight, org-roam is compiled against the straight copy of org, and
# magit-section needs a recent transient. Both are optional.
ORG_PATH := $(wildcard $(STRAIGHT_BUILD_DIR)/org)
TRANSIENT_PATH := $(call find-dep,transient)
# Only `make lint' uses package-lint. Without it, only checkdoc runs.
PACKAGE_LINT_PATH := $(call find-dep,package-lint)

# Build load path. Dependencies that were not found are empty and drop out.
DEP_PATHS = $(ORG_PATH) $(TRANSIENT_PATH) $(COMPAT_PATH) $(COND_LET_PATH) \
  $(LLAMA_PATH) $(SEQ_PATH) $(DASH_PATH) $(S_PATH) $(F_PATH) $(EMACSQL_PATH) \
  $(MAGIT_SECTION_PATH) $(ORG_ROAM_PATH)
LOAD_PATH = -L . $(addprefix -L ,$(DEP_PATHS)) \
  -L $(CUSTOM_PACKAGE_DIR) -L $(STANDARD_PACKAGE_DIR)

# Load the .el files and not the .elc files. The dependencies may have been
# compiled by another version of Emacs, and such .elc files can fail to load.
# jka-compr comes first because Emacs can ship its own .el files compressed.
LOAD_SOURCE = -l jka-compr --eval '(setq load-suffixes (list ".el"))'

# Batch mode flags
BATCH_FLAGS = --batch --no-init-file $(LOAD_SOURCE) $(LOAD_PATH)

# Start of every command that runs the tests of the core package
RUN_CORE_TESTS = $(EMACS) $(BATCH_FLAGS) -l ert -l $(PACKAGE) -l $(TEST_FILE)

# Start of every command that needs the tests of all files
LOAD_ALL_TESTS = $(EMACS) $(BATCH_FLAGS) -l ert $(addprefix -l ,$(TEST_FILES))

# Start of the linter and the formatter. The test files are loaded because
# their macros declare how a call is indented.
RUN_CHECKS = $(LOAD_ALL_TESTS) $(addprefix -L ,$(PACKAGE_LINT_PATH)) -l $(DEV_FILE)

# ==============================================================================
# Targets
# ==============================================================================

.PHONY: all test test-batch test-core test-nav test-html test-generator \
        test-unit test-integration test-edge test-regression test-perf \
        test-verbose test-specific test-quick test-interactive coverage \
        check-deps compile compile-tests compile-all \
        lint format format-check check-spelling check-links check \
        info install install-info install-lisp install-user install-lisp-user \
        install-info-user uninstall uninstall-user clean distclean help \
        list-tests count-tests

all: compile info

# ==============================================================================
# Dependency Checking
# ==============================================================================

check-deps: ## Check that all dependencies are available
	@echo "Checking dependencies..."
	@if [ -z "$(ORG_ROAM_PATH)" ]; then \
		echo "ERROR: org-roam not found"; \
		echo "  Install with: M-x package-install RET org-roam RET"; \
		echo "  Or set STRAIGHT_BUILD_DIR (now: $(STRAIGHT_BUILD_DIR))"; \
		exit 1; \
	else \
		echo "✓ org-roam: $(ORG_ROAM_PATH)"; \
	fi
	@if [ -n "$(EMACSQL_PATH)" ]; then echo "✓ emacsql: $(EMACSQL_PATH)"; fi
	@if [ -n "$(MAGIT_SECTION_PATH)" ]; then echo "✓ magit-section: $(MAGIT_SECTION_PATH)"; fi
	@if [ -n "$(DASH_PATH)" ]; then echo "✓ dash: $(DASH_PATH)"; fi
	@if [ -n "$(S_PATH)" ]; then echo "✓ s: $(S_PATH)"; fi
	@if [ -n "$(F_PATH)" ]; then echo "✓ f: $(F_PATH)"; fi
	@if [ -n "$(COMPAT_PATH)" ]; then echo "✓ compat: $(COMPAT_PATH)"; fi
	@if [ -n "$(COND_LET_PATH)" ]; then echo "✓ cond-let: $(COND_LET_PATH)"; else echo "⚠ cond-let: not found (may need: M-x package-install RET cond-let)"; fi
	@if [ -n "$(LLAMA_PATH)" ]; then echo "✓ llama: $(LLAMA_PATH)"; else echo "⚠ llama: not found (may need: M-x package-install RET llama)"; fi
	@echo "Dependency check complete."

# ==============================================================================
# Testing
# ==============================================================================

test: check-deps test-batch ## Run all tests (default test target)

test-batch: ## Run all tests in batch mode
	@echo "Running all tests..."
	$(LOAD_ALL_TESTS) -f ert-run-tests-batch-and-exit

test-core: ## Run the tests of the core package only
	@echo "Running core tests..."
	$(RUN_CORE_TESTS) -f ert-run-tests-batch-and-exit

test-unit: ## Run unit tests only
	@echo "Running unit tests..."
	$(RUN_CORE_TESTS) --eval '(ert-run-tests-batch-and-exit "^test-\\(parse\\|extract\\|next-letter\\|validate\\|suggest\\|find\\|index\\)")'

test-integration: ## Run integration tests only
	@echo "Running integration tests..."
	$(RUN_CORE_TESTS) --eval '(ert-run-tests-batch-and-exit "^test-\\(insert\\|bidirectional\\|mode\\)")'

test-edge: ## Run edge case tests only
	@echo "Running edge case tests..."
	$(RUN_CORE_TESTS) --eval '(ert-run-tests-batch-and-exit "^test-edge")'

test-regression: ## Run regression tests only
	@echo "Running regression tests..."
	$(RUN_CORE_TESTS) --eval '(ert-run-tests-batch-and-exit "^test-regression")'

test-perf: ## Run performance tests only
	@echo "Running performance tests..."
	$(RUN_CORE_TESTS) --eval '(ert-run-tests-batch-and-exit "^test-perf")'

test-verbose: ## Run all tests with verbose output
	@echo "Running tests with verbose output..."
	$(LOAD_ALL_TESTS) --eval '(setq ert-batch-print-level 10)' \
		--eval '(setq ert-batch-print-length 100)' \
		-f ert-run-tests-batch-and-exit

test-specific: ## Run a specific test (use TEST=test-name)
	@echo "Running test: $(TEST)..."
	$(LOAD_ALL_TESTS) --eval "(ert-run-tests-batch-and-exit '$(TEST))"

test-nav: ## Run the tests of the transient navigation menu
	@echo "Running navigation tests..."
	$(EMACS) $(BATCH_FLAGS) \
		-l ert \
		-l test-autoslip-roam-nav.el \
		-f ert-run-tests-batch-and-exit

test-html: ## Run the tests of the browser dashboard
	@echo "Running dashboard tests..."
	$(EMACS) $(BATCH_FLAGS) \
		-l ert \
		-l test-autoslip-roam-html.el \
		-f ert-run-tests-batch-and-exit

test-generator: ## Run the tests of the subtree note generator
	@echo "Running generator tests..."
	$(EMACS) $(BATCH_FLAGS) \
		-l ert \
		-l test-autoslip-subtree-notes-generator.el \
		-f ert-run-tests-batch-and-exit

coverage: ## Run all tests and list the functions that no test calls
	$(RUN_CHECKS) -f autoslip-checks-coverage

test-quick: ## Run quick test suite (parsing and validation)
	@echo "Running quick tests..."
	$(RUN_CORE_TESTS) --eval '(ert-run-tests-batch-and-exit "^test-\\(parse\\|validate\\)")'

test-interactive: ## Run tests interactively in Emacs
	@echo "Running tests interactively..."
	$(EMACS) $(LOAD_PATH) \
		-l ert \
		$(addprefix -l ,$(TEST_FILES)) \
		--eval "(ert t)"

# ==============================================================================
# Compilation
# ==============================================================================

# Emacs Lisp has no separate type checker. The byte compiler finds unknown
# functions and variables and calls with the wrong number of arguments.
# A warning in a package file stops the build.
compile: $(PACKAGE_FILES:.el=.elc) ## Byte-compile the package files

$(OPTIONAL_FILES:.el=.elc): $(PACKAGE:.el=.elc)
autoslip-roam-html.elc: autoslip-roam-nav.elc

autoslip-%.elc: autoslip-%.el
	@echo "Byte-compiling $<..."
	$(EMACS) $(BATCH_FLAGS) \
		--eval '(setq byte-compile-error-on-warn t)' \
		-f batch-byte-compile $<

compile-tests: $(TEST_FILES:.el=.elc) ## Byte-compile the test files

test-%.elc: test-%.el %.elc
	@echo "Byte-compiling $<..."
	$(EMACS) $(BATCH_FLAGS) -f batch-byte-compile $<

compile-all: compile compile-tests ## Compile all Emacs Lisp files

# ==============================================================================
# Documentation
# ==============================================================================

info: $(INFO_FILE) ## Build Info documentation

$(INFO_FILE): $(TEXI_FILE)
	@echo "Building Info documentation..."
	@if command -v makeinfo >/dev/null 2>&1; then \
		makeinfo --no-split $(TEXI_FILE) -o $(INFO_FILE); \
		echo "Generated $(INFO_FILE)"; \
	else \
		echo "ERROR: makeinfo not found. Install texinfo package."; \
		echo "  macOS: brew install texinfo"; \
		echo "  Debian/Ubuntu: sudo apt-get install texinfo"; \
		echo "  RHEL/CentOS: sudo yum install texinfo"; \
		exit 1; \
	fi

# ==============================================================================
# Linting, Formatting, Spelling, and Links
# ==============================================================================

lint: ## Run checkdoc and package-lint on all Emacs Lisp files
	@echo "Running the linters..."
	$(RUN_CHECKS) -f autoslip-checks-lint $(LISP_FILES)

format: ## Indent all Emacs Lisp files and remove trailing white space
	$(RUN_CHECKS) -f autoslip-checks-format $(LISP_FILES)

format-check: ## Report files that `make format' would change
	@echo "Checking the format..."
	$(RUN_CHECKS) -f autoslip-checks-format-check $(LISP_FILES)

check-spelling: ## Check the spelling (needs aspell, uses codespell if found)
	@echo "Checking the spelling..."
	sh dev/check-spelling.sh

check-links: ## Check the links in the documentation (needs Python and a network)
	@echo "Checking the links..."
	python3 dev/check-links.py README.md autoslip-roam.texi

check: lint format-check compile-all check-spelling test ## Run all checks but check-links

# ==============================================================================
# Installation (System-wide, requires sudo)
# ==============================================================================

install: install-lisp install-info ## Install package and documentation system-wide

install-lisp: compile ## Install Emacs Lisp files system-wide
	@echo "Installing Emacs Lisp files to $(LISPDIR)..."
	install -d $(LISPDIR)
	install -m 644 $(PACKAGE_FILES) $(PACKAGE_FILES:.el=.elc) $(LISPDIR)/
	@echo "Installed to $(LISPDIR)"

install-info: info ## Install Info documentation system-wide
	@echo "Installing Info documentation to $(INFODIR)..."
	install -d $(INFODIR)
	install -m 644 $(INFO_FILE) $(INFODIR)/
	@if command -v install-info >/dev/null 2>&1; then \
		install-info --info-dir=$(INFODIR) $(INFODIR)/$(INFO_FILE) 2>/dev/null || true; \
		echo "Registered $(INFO_FILE) in Info directory"; \
	else \
		echo "Warning: install-info not found, manual dir entry may be needed"; \
	fi
	@echo "Installed to $(INFODIR)"
	@echo ""
	@echo "Access in Emacs with: C-h i d m Autoslip Roam RET"

uninstall: ## Uninstall from system directories
	@echo "Uninstalling from system directories..."
	rm -f $(addprefix $(LISPDIR)/,$(PACKAGE_FILES) $(PACKAGE_FILES:.el=.elc))
	rmdir $(LISPDIR) 2>/dev/null || true
	@if command -v install-info >/dev/null 2>&1; then \
		install-info --delete --info-dir=$(INFODIR) $(INFODIR)/$(INFO_FILE) 2>/dev/null || true; \
	fi
	rm -f $(INFODIR)/$(INFO_FILE)
	@echo "Uninstallation complete"

# ==============================================================================
# Installation (User-local, no sudo required)
# ==============================================================================

install-user: install-lisp-user install-info-user ## Install to user directories (no sudo)

install-lisp-user: compile ## Install Emacs Lisp files to user directory
	@echo "Installing Emacs Lisp files to $(USER_LISPDIR)..."
	mkdir -p $(USER_LISPDIR)
	cp $(PACKAGE_FILES) $(PACKAGE_FILES:.el=.elc) $(USER_LISPDIR)/
	@echo "Installed to $(USER_LISPDIR)"
	@echo ""
	@echo "Add to your init.el:"
	@echo '  (add-to-list '\''load-path "$(USER_LISPDIR)")'

install-info-user: info ## Install Info documentation to user directory
	@echo "Installing Info documentation to $(USER_INFODIR)..."
	mkdir -p $(USER_INFODIR)
	cp $(INFO_FILE) $(USER_INFODIR)/
	@echo "Installed to $(USER_INFODIR)"
	@echo ""
	@echo "Add to your init.el:"
	@echo '  (add-to-list '\''Info-additional-directory-list "$(USER_INFODIR)")'
	@echo ""
	@echo "Then access in Emacs with: C-h i d m Autoslip Roam RET"

uninstall-user: ## Uninstall from user directories
	@echo "Uninstalling from user directories..."
	rm -f $(addprefix $(USER_LISPDIR)/,$(PACKAGE_FILES) $(PACKAGE_FILES:.el=.elc))
	rmdir $(USER_LISPDIR) 2>/dev/null || true
	rm -f $(USER_INFODIR)/$(INFO_FILE)
	@echo "Uninstallation complete"

# ==============================================================================
# Cleaning
# ==============================================================================

clean: ## Remove compiled files
	@echo "Cleaning..."
	rm -f *.elc
	rm -f *~
	rm -f \#*\#
	rm -rf /tmp/autoslip-test-*
	rm -rf /tmp/folgezettel-test-*

distclean: clean ## Remove all generated files
	@echo "Deep cleaning..."
	rm -f $(INFO_FILE)

# ==============================================================================
# Utilities
# ==============================================================================

list-tests: ## List all test names
	@echo "Available tests:"
	@grep -ho '^(ert-deftest [a-z0-9_-]*' $(TEST_FILES) | sed 's/(ert-deftest /  /'

count-tests: ## Count total number of tests
	@printf "Total tests: %d\n" $$(cat $(TEST_FILES) | grep -c '^(ert-deftest')

# ==============================================================================
# Help
# ==============================================================================

help: ## Show this help message
	@echo "Autoslip Roam Makefile"
	@echo "=============================="
	@echo ""
	@echo "Usage: make [target]"
	@echo ""
	@echo "Main Targets:"
	@echo "  all              Build package and documentation (default)"
	@echo "  test             Run all tests"
	@echo "  install          Install system-wide (requires sudo)"
	@echo "  install-user     Install to user directory (no sudo)"
	@echo "  clean            Remove compiled files"
	@echo ""
	@echo "All Targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  %-18s %s\n", $$1, $$2}'
	@echo ""
	@echo "Examples:"
	@echo "  make test                  # Run all tests"
	@echo "  make test-unit             # Run unit tests only"
	@echo "  make info                  # Build Info documentation"
	@echo "  make install-user          # Install without sudo"
	@echo "  make test-specific TEST=test-parse-address-single-number"
	@echo "  make EMACS=/path/to/emacs test"
	@echo ""
	@echo "Documentation:"
	@echo "  After installing, access the Info manual in Emacs:"
	@echo "  C-h i d m Autoslip Roam RET"
