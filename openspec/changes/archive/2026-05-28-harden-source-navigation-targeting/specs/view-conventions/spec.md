## MODIFIED Requirements

### Requirement: Type-aware highlight family installation

The module SHALL install idempotent `hi default link` defaults for the nine
highlight groups that form the shared type-aware visual surface for panel
views:

- `DapperVariablesString`   -> `String`
- `DapperVariablesNumber`   -> `Number`
- `DapperVariablesBoolean`  -> `Boolean`
- `DapperVariablesFunction` -> `Function`
- `DapperVariablesNullish`  -> `Constant`
- `DapperVariablesObject`   -> `Type`
- `DapperVariablesError`    -> `DiagnosticError`
- `DapperVariablesName`     -> `Identifier`
- `DapperVariablesMeta`     -> `Comment`

The names are preserved verbatim from variables-view's prior ownership of the
family. They are NOT renamed by this change because users may have re-linked
them in colorschemes and renaming is a user-visible API break.

The install MUST run at first require and MUST also be re-run after
colorscheme changes. Every runtime install MUST use default links so a user
or colorscheme-provided non-default relink is not clobbered. A second require
without a relevant runtime event MUST remain idempotent and MUST NOT perform
unbounded duplicate installation work.

#### Scenario: Defaults are installed on first require
- **WHEN** a consumer invokes
  `require("nvim-dapper.views.conventions")` for the first time in
  a fresh Neovim session
- **THEN** every group in the table above exists and is linked via
  `hi default link` to its listed default
- **AND** no error or warning is raised

#### Scenario: Second require does not duplicate install work
- **WHEN** a consumer invokes
  `require("nvim-dapper.views.conventions")` a second time without a
  colorscheme event or explicit reset
- **THEN** no additional highlight installation work is required solely because
  of the second require
- **AND** every group remains linked

#### Scenario: User re-link survives second require
- **WHEN** the user re-links `DapperVariablesString` to a custom
  group `MyString` between first and second require
- **THEN** after the second require, `DapperVariablesString`
  remains linked to `MyString` (the second require does NOT
  overwrite the user's link)

#### Scenario: Colorscheme reload restores cleared defaults
- **WHEN** a colorscheme reload clears `DapperVariablesString`
- **AND** the `ColorScheme` event runs after that reload
- **THEN** `DapperVariablesString` is linked to `String` again via the
  documented default-link behavior

#### Scenario: Colorscheme user relink survives reinstall
- **WHEN** a colorscheme reload links `DapperVariablesString` to custom group
  `MyString`
- **AND** the `ColorScheme` event runs after that reload
- **THEN** `DapperVariablesString` remains linked to `MyString`
- **AND** Dapper does not overwrite the user's colorscheme link with `String`
