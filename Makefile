HLJOD_MINI_NVIM ?= $(HOME)/.local/share/nvim/lazy/mini.nvim

test:
	HLJOD_MINI_NVIM="$(HLJOD_MINI_NVIM)" nvim --headless --noplugin -u tests/minimal_init.lua \
		-c "lua require('mini.test').setup()" \
		-c "lua MiniTest.run()"

check-public:
	./scripts/check-public.sh

lint: check-public
	./scripts/check-callback-guards.sh
	./scripts/check-em-dash.sh
	stylua --check lua/ tests/
	selene lua/ tests/

.PHONY: test check-public lint
