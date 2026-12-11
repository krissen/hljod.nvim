NVIM ?= nvim

test:
	$(NVIM) --headless --noplugin -u tests/minimal_init.lua -c "lua require('mini.test').setup()" -c "lua MiniTest.run()" -c "cquit 1"

deps/mini.nvim:
	git clone --filter=blob:none https://github.com/nvim-mini/mini.nvim $@
