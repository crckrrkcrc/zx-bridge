# Offline integration checks against the packaged executable.
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
    $bridge = (Resolve-Path 'bin/zxbridge.exe').Path
    $work = (New-Item -ItemType Directory -Force (Join-Path '.tmp' ('cli-' + [guid]::NewGuid()))).FullName
    $config = 'config/zxbridge.example.json'
    function Invoke-Bridge([int]$expected, [string[]]$arguments) {
        $json = & $bridge @arguments --config $config --json
        $code = $LASTEXITCODE
        if ($code -ne $expected) { throw "Expected $expected, got $code. $json" }
        return $json | ConvertFrom-Json
    }
    function Check([bool]$condition, [string]$message) {
        if (!$condition) { throw $message }
    }
    $white = 'tests/golden/before-enter.png'
    $red = 'tests/golden/after-enter.png'
    $output = Join-Path $work (([char]0x0416).ToString() + ' ' + [char]0x6570 + '/screen.txt')
    $r = Invoke-Bridge 0 @('screen-text','--image',$white,'--out',$output,'--width','4','--height','2')
    Check (($r.text -ceq "++++`n++++`n") -and ([IO.File]::ReadAllText($output) -ceq $r.text)) 'ASCII mismatch'
    $r = Invoke-Bridge 0 @('compare','--current',$white,'--golden',$red,'--diff-out',(Join-Path $work 'diff.png'))
    Check ((!$r.match) -and ($r.diffRatio -eq 1) -and (Test-Path $r.diffImage)) 'Image difference mismatch'
    $r = Invoke-Bridge 0 @('wait-image','--image',$white,'--golden',$white)
    Check ($r.match) 'Golden comparison failed'
    $r = Invoke-Bridge 8 @('wait-text','--image',$white,'--contains','X','--timeout-ms','40','--poll-ms','5')
    Check ($r.error.code -eq 'WAIT_TIMEOUT') 'Missing timeout'
    $scriptFile = Join-Path $work 'regression.json'
    $report = Join-Path $work 'report.json'
    foreach ($invalid in @('{"steps":[]}', '{"name":"x","steps":[]}', '{"name":3,"timeoutMs":10,"steps":[]}', '{"name":"x","timeoutMs":1.5,"steps":[]}', '{"name":"x","timeoutMs":0,"steps":[]}')) {
        [IO.File]::WriteAllText($scriptFile,$invalid)
        $r = Invoke-Bridge 2 @('run-script',$scriptFile,'--dry-run')
        Check ($r.error.code -eq 'INVALID_ARGUMENTS') 'Invalid script header accepted'
    }
    [IO.File]::WriteAllText($scriptFile,'{"name":"negative","timeoutMs":5000,"steps":[{"cmd":"compare","current":"tests/golden/before-enter.png","golden":"tests/golden/after-enter.png"},{"cmd":"version"}]}')
    $r = Invoke-Bridge 10 @('run-script',$scriptFile,'--report',$report,'--continue-on-error')
    Check (($r.failedStep -eq 1) -and $r.steps[1].ok -and ((Get-Content $report -Raw | ConvertFrom-Json).error.code -eq 'IMAGE_MISMATCH')) 'Failure report mismatch'
    $r = Invoke-Bridge 0 @('run-script',$scriptFile,'--dry-run','--report',(Join-Path $work 'dry.json'))
    Check ($r.dryRun -and !(Test-Path (Join-Path $work 'dry.json'))) 'Unexpected dry-run side effect'
    $request = '{"id":7,"method":"version","jsonrpc":"2.0"}'
    $reply = $request | & $bridge serve --transport stdio --config $config | ConvertFrom-Json
    Check (($reply.id -eq 7) -and ($reply.result.name -eq 'zxbridge')) ("JSON-RPC mismatch " + ($reply | ConvertTo-Json -Compress))

    # Reserve an ephemeral port for the loopback HTTP check.
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()
    $tokenFile = Join-Path $work 'token'
    $quotedToken = '"' + $tokenFile + '"'
    $server = Start-Process -FilePath $bridge -ArgumentList @('serve','--transport','http','--config',$config,'--generate-token','--token-file',$quotedToken,'--port',$port) -PassThru -WindowStyle Hidden
    try {
        $url = "http://127.0.0.1:$port/v1/ping"
        $until = [DateTime]::UtcNow.AddSeconds(5)
        do {
            try {
                $headers = @{ Authorization = 'Bearer ' + [IO.File]::ReadAllText($tokenFile) }
                $ping = Invoke-RestMethod $url -Headers $headers -TimeoutSec 1
                if ($ping.ok) { break }
            } catch { Start-Sleep -Milliseconds 50 }
        } while ([DateTime]::UtcNow -lt $until -and !$server.HasExited)
        Check ([bool]$ping.ok) 'HTTP bearer request failed'
        try { Invoke-RestMethod $url -TimeoutSec 2; throw 'Missing HTTP authentication' }
        catch { if ($_.Exception.Response.StatusCode.value__ -ne 401) { throw } }
    } finally { if (!$server.HasExited) { $server.Kill(); $server.WaitForExit() }; $server.Dispose() }
    Write-Output 'CLI, image, report, JSON-RPC and loopback HTTP checks passed.'
} finally { Pop-Location }
