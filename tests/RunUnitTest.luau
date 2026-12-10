--!strict
-- Start Play, then run this on the server: require(game.ServerStorage.UnitTest.RunUnitTest)()

const ServerStorage = game:GetService("ServerStorage")

type Expect = {
	equal: (actual: any, expected: any) -> (),
	near: (actual: number, expected: number, tolerance: number) -> (),
	throws: (callback: () -> (), message: string) -> (),
}

export type Context = {
	expect: Expect,
	test: (name: string, callback: () -> ()) -> (),
}

export type Totals = {
	passed: number,
	failed: number,
}

const expect: Expect = {
	equal = function(actual, expected)
		if actual ~= expected then
			error(`expected {expected}, got {actual}`, 2)
		end
	end,
	near = function(actual, expected, tolerance)
		if not (math.abs(actual - expected) <= tolerance) then
			error(`expected {expected} within {tolerance}, got {actual}`, 2)
		end
	end,
	throws = function(callback, message)
		const success, result = pcall(callback :: () -> any)
		if success then
			error("expected the function to throw", 2)
		end
		if string.find(tostring(result), message, 1, true) == nil then
			error(`expected an error containing "{message}", got "{result}"`, 2)
		end
	end,
}

const function runUnitTest(filter: string?): Totals
	const totals = { passed = 0, failed = 0 }

	for _, module in ServerStorage.UnitTest.Cases:GetChildren() do
		if filter ~= nil and string.find(module.Name, filter, 1, true) == nil then
			continue
		end
		const runCases = (require :: any)(module)
		runCases({
			expect = expect,
			test = function(name: string, callback: () -> ())
				const success, message = pcall(callback :: () -> any)
				if success then
					totals.passed += 1
					print(`[PASS] {module.Name} > {name}`)
				else
					totals.failed += 1
					warn(`[FAIL] {module.Name} > {name} | {message}`)
				end
			end,
		})
	end

	print(`[SUMMARY] {totals.passed} passed, {totals.failed} failed`)
	return totals
end

return runUnitTest
