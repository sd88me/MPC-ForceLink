-- Run a mock-API test with every access to the globals `mpc` and the device table traced.
-- Usage: lua5.4 api_trace.lua <DeviceName> <test.lua> <trace-out>
-- Each trace line: "get <path>" or "set <path>" or "call <path> <argc>". Numeric keys show as [].
local devName, testFile, outFile = arg[1], arg[2], arg[3]
local seen = {}
local out = assert(io.open(outFile, "w"))
local function log(s) if not seen[s] then seen[s] = true; out:write(s, "\n"); out:flush() end end
local real = setmetatable({}, {__mode = "k"})   -- proxy -> real
local cache = setmetatable({}, {__mode = "k"})  -- real -> {path -> proxy}
local function key(k) return (type(k) == "number") and "[]" or ("." .. tostring(k)) end
local wrap
local function unwrap(v) return real[v] or v end
wrap = function(v, path)
    local t = type(v)
    if t == "function" then
        return function(...)
            local n = select("#", ...)
            local args = table.pack(...)
            local first = args[1]
            local colon = n > 0 and real[first] ~= nil and path:sub(1, #path - #path:match("[^.%[%]]*$") - 1) == real_path_of(first)
            log("call " .. path .. " " .. (colon and (n - 1) .. " colon" or tostring(n)))
            for i = 1, n do args[i] = unwrap(args[i]) end
            return v(table.unpack(args, 1, n))
        end
    elseif t == "table" then
        if real[v] then return v end
        cache[v] = cache[v] or {}
        if cache[v][path] then return cache[v][path] end
        local p = setmetatable({}, {
            __index = function(_, k)
                local np = path .. key(k)
                local r = v[k]
                log("get " .. np .. (r == nil and " NIL" or ""))
                return wrap(r, np)
            end,
            __newindex = function(_, k, x) log("set " .. path .. key(k)); v[k] = unwrap(x) end,
            __pairs = function() return function(_, k) local nk, nv = next(v, k); if nk ~= nil then return nk, wrap(nv, path .. key(nk)) end end, nil, nil end,
            __len = function() return #v end,
            __call = function(_, ...) log("call " .. path .. " (table)"); return v(...) end,
            __eq = function(a, b) return unwrap(a) == unwrap(b) end,
        })
        real[p] = v
        cache[v][path] = p
        return p
    end
    return v
end
local paths = setmetatable({}, {__mode = "k"})
function real_path_of(p) return paths[p] end
local oldwrap = wrap
wrap = function(v, path) local p = oldwrap(v, path); if type(p) == "table" and real[p] then paths[p] = path end; return p end

local names = {mpc = "mpc", [devName] = "<dev>"}
local G = {}
setmetatable(_G, {
    __newindex = function(t, k, v)
        if names[k] and type(v) == "table" and not real[v] then G[k] = v; rawset(t, k, nil); return end
        rawset(t, k, v)
    end,
    __index = function(t, k) if names[k] and G[k] then return wrap(G[k], names[k]) end end,
})
local ok, err = pcall(dofile, testFile)
out:close()
if not ok then io.stderr:write("test failed: ", tostring(err), "\n"); os.exit(1) end
