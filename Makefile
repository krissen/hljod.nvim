HLJOD_MINI_NVIM ?= $(HOME)/.local/share/nvim/lazy/mini.nvim

deps/mini.nvim:
	git clone --depth 1 https://github.com/echasnovski/mini.nvim.git deps/mini.nvim

# Made before nvim starts: mkdir(dir, "p") in Neovim fails with E739 when several test runs
# create the same directory at once, and mkdir -p does not.
.tmp/tests:
	mkdir -p $@

test: | .tmp/tests
	HLJOD_MINI_NVIM="$(HLJOD_MINI_NVIM)" nvim --headless --noplugin -u tests/minimal_init.lua \
		-c "lua require('mini.test').setup()" \
		-c "lua MiniTest.run({ collect = { filter_cases = dofile('tests/helpers.lua').shard(vim.env.HLJOD_TEST_SHARD) } })"

check-public:
	./scripts/check-public.sh

types:
	./scripts/check-types.sh

# :helptags on a copy of doc/; a duplicate tag fails.
check-help:
	nvim --clean --headless -l scripts/check-help.lua

lint: check-public check-help types
	./scripts/check-callback-guards.sh
	./scripts/check-em-dash.sh
	stylua --check lua/ tests/ scripts/
	selene lua/ tests/ scripts/

.PHONY: test check-public check-help types lint
