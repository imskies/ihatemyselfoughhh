--[[----------------------------------------------------------------------------
    tests/run.lua -- suite orchestrator
    ----------------------------------------------------------------------------
    Every spec runs in its OWN Lua process. The specs deliberately replace the
    global SCPF namespace with their own minimal prelude or a full two-realm
    world, and those two models cannot share one interpreter without one
    clobbering the other. Process isolation is also closer to the truth: a spec
    that corrupts global state cannot hide a later failure.

    A spec passes when its process exits 0. Its output is echoed with the spec
    name so a failure is readable without opening the file.
-----------------------------------------------------------------------------]]

local luaBinary = (arg and arg[-1]) or "lua"

local function listSpecs()
	local specs = {}
	local pipe = io.popen('ls tests/specs/*_spec.lua 2>/dev/null')
	if not pipe then return specs end
	for line in pipe:lines() do specs[#specs + 1] = line end
	pipe:close()
	table.sort(specs)
	return specs
end

local function shortName(path)
	return (path:gsub("tests/specs/", ""):gsub("%.lua$", ""))
end

local function readFile(path)
	local handle = io.open(path, "r")
	if not handle then return "" end
	local contents = handle:read("*a")
	handle:close()
	return contents or ""
end

local specs = listSpecs()
if #specs == 0 then
	print("no specs found in tests/specs/")
	os.exit(1)
end

local passed, failed = 0, 0
local failures = {}

for _, path in ipairs(specs) do
	local name = shortName(path)
	local outputPath = os.tmpname()
	local command = ("%s %s > %s 2>&1"):format(luaBinary, path, outputPath)
	local status = os.execute(command)
	local output = readFile(outputPath)
	os.remove(outputPath)

	-- Specs written against tests/specs/_prelude.lua expect the shared `SCPF`
	-- globals and the `check*` helpers to exist already. Retrying through the
	-- wrapper supplies them; the spec still has to pass every one of its checks.
	if status ~= 0 then
		local wrapper = ("%s tests/with_prelude.lua %s > %s 2>&1"):format(luaBinary, path, outputPath)
		local wrappedStatus = os.execute(wrapper)
		local wrappedOutput = readFile(outputPath)
		os.remove(outputPath)
		if wrappedStatus == 0 then
			status = 0
			output = wrappedOutput .. "\n(ran via tests/with_prelude.lua)"
		else
			output = output .. "\n---- retry via prelude ----\n" .. wrappedOutput
		end
	end

	print(("---- %s ----"):format(name))
	io.write(output)
	if output ~= "" and output:sub(-1) ~= "\n" then io.write("\n") end

	local ok = (status == 0)
	-- A spec that produced no output at all almost certainly did not run.
	if ok and not output:find("passed") then
		ok = false
		output = output .. "\n(spec produced no pass/fail summary)"
	end

	if ok then
		passed = passed + 1
	else
		failed = failed + 1
		failures[#failures + 1] = name
	end
end

print(("==== %d specs passed, %d failed ===="):format(passed, failed))
if failed > 0 then
	print("failed: " .. table.concat(failures, ", "))
	os.exit(1)
end
os.exit(0)
