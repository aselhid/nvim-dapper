# extract-view-conventions-module

Extract the shared view-author conventions module out of `variables-view` into its own capability (`view-conventions` at `nvim-dapper.views.conventions`) so sibling views consume a path that reflects ownership. Bundles a fix for the `terminated` → `session_terminated` event-kind name typo in the variables-view spec.
