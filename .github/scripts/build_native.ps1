[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('3.2', '3.4')]
    [string]$RubyAbi,

    [Parameter(Mandatory = $true)]
    [string]$OutputRoot,

    [ValidateSet('Release', 'RelWithDebInfo')]
    [string]$Configuration = 'Release'
)

$ErrorActionPreference = 'Stop'

function Invoke-Checked {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Command,

        [Parameter(ValueFromRemainingArguments = $true)]
        [string[]]$Arguments
    )

    & $Command @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Command failed with exit code $LASTEXITCODE"
    }
}

$repositoryRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$nativeRoot = Join-Path $repositoryRoot 'seoul_space_verify\native'
$stageRoot = [IO.Path]::GetFullPath($OutputRoot)
$modules = @{
    adjacency = 'rm_door_adjacency_inspector.so'
    edge = 'edge_classification_inspector.so'
    orientation = 'face_orientation_inspector.so'
    overlap = 'solid_overlap_inspector.so'
}

foreach ($module in $modules.GetEnumerator()) {
    $sourceRoot = Join-Path $nativeRoot $module.Key
    $buildRoot = Join-Path $sourceRoot "build\ci-ruby$RubyAbi"
    $binaryRoot = Join-Path $buildRoot 'output'

    $configureArguments = @(
        '-S', $sourceRoot,
        '-B', $buildRoot,
        '-A', 'x64',
        "-DSEOULSPACE_RUBY_ABI=$RubyAbi",
        "-DSEOULSPACE_NATIVE_OUTPUT_DIRECTORY=$binaryRoot",
        '-DBUILD_TESTING=ON'
    )
    Invoke-Checked -Command 'cmake' -Arguments $configureArguments

    Invoke-Checked -Command 'cmake' -Arguments @(
        '--build', $buildRoot, '--config', $Configuration, '--parallel'
    )
    Invoke-Checked -Command 'ctest' -Arguments @(
        '--test-dir', $buildRoot, '-C', $Configuration, '--output-on-failure'
    )

    $sourceBinary = Join-Path $binaryRoot $module.Value
    if (-not (Test-Path -LiteralPath $sourceBinary -PathType Leaf)) {
        throw "Expected native binary was not built: $sourceBinary"
    }

    $destinationDirectory = Join-Path $stageRoot "seoul_space_verify\native\$($module.Key)"
    New-Item -ItemType Directory -Force -Path $destinationDirectory | Out-Null
    Copy-Item -LiteralPath $sourceBinary -Destination (Join-Path $destinationDirectory $module.Value) -Force
}

Write-Output "Staged Verify native binaries for Ruby $RubyAbi in $stageRoot"
