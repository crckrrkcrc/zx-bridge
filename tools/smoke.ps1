# Run on an interactive Windows desktop after tools\build.bat.
param([string]$EmulatorDir = 'C:\Emulators\UnrealSpeccy')
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
    $bridge = (Resolve-Path 'bin/zxbridge.exe').Path
    $sandbox = New-Item -ItemType Directory -Force (Join-Path '.tmp' ('desktop-' + [guid]::NewGuid()))
    $runtime = New-Item -ItemType Directory (Join-Path $sandbox.FullName 'emulator')
    Get-ChildItem -LiteralPath $EmulatorDir -File | Copy-Item -Destination $runtime.FullName
    $config = Get-Content 'config/zxbridge.example.json' -Raw | ConvertFrom-Json
    $profile = $config.profiles.spectrum
    $profile.emulator.exe = Join-Path $runtime.FullName 'emul.exe'
    $profile.emulator.workingDir = $runtime.FullName
    $profile.output.dir = $sandbox.FullName
    $profile.output.stateFile = Join-Path $sandbox.FullName 'state.json'
    $profile.output.reportFile = Join-Path $sandbox.FullName 'report.json'
    $configFile = Join-Path $sandbox.FullName 'config.json'
    [IO.File]::WriteAllText($configFile, ($config | ConvertTo-Json -Depth 10))
    try {
        & $bridge run-script tests/keyboard.json --config $configFile --report (Join-Path $sandbox.FullName 'keyboard-report.json') --timeout-ms 15000 --json
        if ($LASTEXITCODE -ne 0) {
            & $bridge screenshot --config $configFile --out (Join-Path $sandbox.FullName 'failure.png') --json
            throw 'Guest keyboard regression failed'
        }
        # The fixture handles Enter by changing its screen from green to red.
        # Bind reset to that key to verify dispatch inside the existing guest.
        $profile.reset = @{method='keys'; keys=@('ZX_ENTER')}
        $profile.input.holdMs = 350
        [IO.File]::WriteAllText($configFile, ($config | ConvertTo-Json -Depth 10))
        $resetReport = Join-Path $sandbox.FullName 'reset-report.json'
        $probe = @{
            name='In-process reset keys'; timeoutMs=15000
            steps=@(
                @{cmd='launch'; file='tests/fixtures/keyboard.sna'; waitWindow=$true}
                @{cmd='focus'}
                @{cmd='wait-image'; golden='tests/golden/before-enter.png'; crop=@(312,232,312,232)}
                @{cmd='reset'}
                @{cmd='wait-image'; golden='tests/golden/after-enter.png'; crop=@(312,232,312,232)}
                @{cmd='wait-window'}
                @{cmd='kill'}
            )
        }
        $probeFile = Join-Path $sandbox.FullName 'reset-keys.json'
        [IO.File]::WriteAllText($probeFile, ($probe | ConvertTo-Json -Depth 10))
        & $bridge run-script $probeFile --config $configFile --report $resetReport --json
        if ($LASTEXITCODE -ne 0) { throw "Reset keys failed. See $resetReport" }
        $result = Get-Content $resetReport -Raw | ConvertFrom-Json
        if (!$result.ok -or $result.steps[3].result.method -ne 'keys' -or
            $result.steps[0].result.pid -ne $result.steps[5].result.pid) {
            throw 'Reset keys did not preserve the emulator process'
        }
    } finally {
        if (Test-Path $profile.output.stateFile) { & $bridge kill --config $configFile --json }
    }
} finally { Pop-Location }
