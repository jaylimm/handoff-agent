@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # install.ps1 is an interactive installer; Write-Host is its intended output.
        'PSAvoidUsingWriteHost',
        # Naming-style rules; renaming internal helpers would add churn without fixing anything.
        'PSUseSingularNouns',
        'PSUseApprovedVerbs',
        # Internal helpers run inside scripts that already handle -WhatIf / confirmation.
        'PSUseShouldProcessForStateChangingFunctions'
    )
}
