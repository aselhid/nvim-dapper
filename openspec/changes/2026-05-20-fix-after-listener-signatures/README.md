# fix-after-listener-signatures

Six `dap.listeners.after.<request>` callbacks in the session manager are
declared as `function(session, body, ...)` but nvim-dap fires request-
response listeners with the signature `function(session, err, body,
request_args)`. The mock adapter follows the same incorrect shape, so the
existing test suite passes despite the live-production payload being
misaligned. This change re-aligns the listeners and the mock to nvim-dap's
real contract, and adds a contract test against the real `mfussenegger/nvim-dap`
listener-dispatch signature shape.
