// Negative fixture (scripts/deps.sh): CommonJS require of a package, and a
// dynamic import whose target is only known at run time.
const leftPad = require('left-pad')
const plugin = await import(process.env.PLUGIN)
console.log(leftPad('x', 3), plugin)
