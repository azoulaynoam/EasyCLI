@{
    RootModule        = 'CliAutocomplete.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = 'a7c3e9f1-2b4d-4e8a-9c1f-6d5e8a7b3c2d'
    Author            = 'CLI AutoComplete'
    Description       = 'In-terminal CLI autocomplete for PowerShell (Windows / cross-platform pwsh)'
    PowerShellVersion = '7.0'
    FunctionsToExport = @('Enable-CliAutocomplete', 'Disable-CliAutocomplete')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
