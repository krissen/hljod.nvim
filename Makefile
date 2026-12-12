HLJOD_MINI_NVIM ?= $(HOME)/.local/share/nvim/lazy/mini.nvim

test:
	HLJOD_MINI_NVIM="$(HLJOD_MINI_NVIM)" nvim --headless --noplugin -u tests/minimal_init.lua \
		-c "lua require('mini.test').setup()" \
		-c "lua MiniTest.run()"

check-public:
	./scripts/check-public.sh

lint: check-public
	stylua --check lua/ tests/ docs/mock/
	selene lua/ tests/ docs/mock/

.PHONY: test check-public lint
