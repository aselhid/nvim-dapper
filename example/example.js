// Example script for manually testing nvim-dapper with vscode-js-debug.
//
// Set a breakpoint on line 10 (const result = add(a, b)), then run:
//   :DapContinue   → hits breakpoint, nvim-dapper panel should show stack/vars
//   :DapStepOver   → step through lines
//   :DapStepIn     → step into `add`
//   dap.up() / dap.down() in REPL → navigate frames, triggers frame_changed

function add(a, b) {
  const sum = a + b;
  return sum;
}

function greet(name) {
  const msg = "Hello, " + name + "!";
  console.log(msg);
  return msg;
}

function main() {
  const test = {
    a:10,
    b: 32
  };
  const result = add(test.a, test.b); // <-- set breakpoint here 
  const greeting = greet("nvim-dapper");
  console.log("Result:", result);
  console.log("Done");
}

main();
