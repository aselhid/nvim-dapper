## 1. Regression Coverage

- [x] 1.1 Add or update stack-view jump tests for a layout where fallback window order includes the console before an editing source window.
- [x] 1.2 Add or update variables-view jump tests for the same console-before-editing fallback case.
- [x] 1.3 Add or update watches-view child-row jump tests for the same console-before-editing fallback case.
- [x] 1.4 Add or update breakpoints-view jump tests for the same console-before-editing fallback case.

## 2. Target Resolution

- [x] 2.1 Implement an eligibility check that rejects Dapper-owned panel/view buffers as source-navigation targets.
- [x] 2.2 Apply the eligibility check to stored source window candidates in stack, variables, watches, and breakpoints views.
- [x] 2.3 Apply the eligibility check to fallback window search in stack, variables, watches, and breakpoints views.
- [x] 2.4 Preserve existing source file loading, cursor placement, notification, and new-split behavior.

## 3. Verification

- [x] 3.1 Run the affected jump-to-source test files.
- [x] 3.2 Run relevant Lua lint/static checks if available.
- [x] 3.3 Run `openspec status --change "fix-go-to-definition-editing-target"` and confirm the change is ready to apply.
