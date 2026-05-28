local M = {}

function M.make(id, content)
  local calls = {}
  return {
    id = id,
    calls = calls,
    request = function(_self, command, args, cb)
      calls[#calls + 1] = { command = command, args = args }
      cb(nil, { content = content or "alpha\nbeta" })
    end,
  }
end

return M
