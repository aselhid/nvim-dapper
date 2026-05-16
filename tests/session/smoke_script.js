// Smoke test script for nvim-dapper session manager.
// Two-frame call stack so `dap.up()` has somewhere to go (frame_changed
// detection canary per proposal.md).
function helper() {
  const x = 1; // breakpoint here
  const y = 2;
  return x + y;
}
function main() {
  return helper();
}
main();
