#Requires -Version 7.5

<#
.SYNOPSIS
    Verifies strict synchronization state JSON validation.
#>

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

Import-Module `
    -Name (Join-Path $PSScriptRoot '..\SK-Deployment.psm1') `
    -Force

$Deployment = Initialize-SKDeployment

$Passed = 0
$Failed = 0

$Tests = @(
    @{
        Name = 'Valid empty JSON object'
        Json = '{}'
        Allowed = $true
    }
    @{
        Name = 'Valid nested JSON object'
        Json = '{"Entries":{"public/index.php":{"Size":249}}}'
        Allowed = $true
    }
    @{
        Name = 'Valid generated synchronization state'
        Json = (New-SKDeploymentState | ConvertTo-Json -Depth 20)
        Allowed = $true
    }
    @{
        Name = 'Empty document'
        Json = ''
        Allowed = $false
    }
    @{
        Name = 'Malformed JSON'
        Json = '{"SchemaVersion":'
        Allowed = $false
    }
    @{
        Name = 'Array root'
        Json = '[]'
        Allowed = $false
    }
    @{
        Name = 'Null root'
        Json = 'null'
        Allowed = $false
    }
    @{
        Name = 'Trailing comma'
        Json = '{"SchemaVersion":1,}'
        Allowed = $false
    }
    @{
        Name = 'JSON comment'
        Json = '{"SchemaVersion":1 /* comment */}'
        Allowed = $false
    }
    @{
        Name = 'Duplicate root property'
        Json = '{"SchemaVersion":1,"SchemaVersion":99}'
        Allowed = $false
    }
    @{
        Name = 'Conflicting property capitalization'
        Json = '{"SchemaVersion":1,"schemaversion":99}'
        Allowed = $false
    }
    @{
        Name = 'Duplicate nested property'
        Json = '{"Entries":{"file.php":{"Size":1,"Size":2}}}'
        Allowed = $false
    }
    @{
        Name = 'Duplicate synchronization entry'
        Json = '{"Entries":{"file.php":{},"file.php":{}}}'
        Allowed = $false
    }
    @{
        Name = 'Conflicting synchronization path capitalization'
        Json = '{"Entries":{"file.php":{},"FILE.php":{}}}'
        Allowed = $false
    }
    @{
        Name = 'Duplicate property inside array'
        Json = '{"Items":[{"Size":1,"Size":2}]}'
        Allowed = $false
    }
    @{
        Name = 'Escaped duplicate property'
        Json = '{"Size":1,"\u0053ize":2}'
        Allowed = $false
    }
    @{
        Name = 'Excessive nesting depth'
        Json = ('{"Nested":' * 25) + '{}' + ('}' * 25)
        Allowed = $false
    }
)

Write-Host "=== Strict JSON validation tests ==="

foreach ($Test in $Tests) {

    $Allowed = $false
    $Details = ''

    try {

        $Allowed = Test-SKDeploymentStateJson `
            -Json $Test.Json

        $Details = 'JSON document accepted.'
    }
    catch {

        $Details = $_.Exception.Message
    }

    if ($Allowed -eq $Test.Allowed) {

        Write-Host "PASSED | $($Test.Name)" `
            -ForegroundColor Green

        $Passed++
    }
    else {

        Write-Host "FAILED | $($Test.Name)" `
            -ForegroundColor Red

        $Failed++
    }

    Write-Host "         $Details"
}

Write-Host "`n=== Strict JSON validation summary ==="

Write-Host "Passed: $Passed"
Write-Host "Failed: $Failed"
Write-Host "Total:  $($Passed + $Failed)"

Write-Host "`n=== Exported module functions ==="

Write-Host "Count: $(@(Get-Command -Module SK-Deployment).Count)"