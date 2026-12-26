# ------------------------------------------------------- local AI server ----
# Asks a llama.cpp server (llama-server), or llama-swap in front of several engines such
# as Basalt and llama.cpp, what it has loaded, next to LM Studio's API.
# Shared: Clawdbot's lib\llamacpp.ps1 is a copy of LocalTokens' src\lib\llamacpp.ps1.
#
# GET /v1/models neither wakes a sleeping model nor writes to the server's log, so it
# can be asked often. A router lists every model with its state; a plain llama-server
# lists the one it runs. llama-swap calls a model "loaded" there from the moment it starts
# loading, so its /running, which tells the two apart, is asked along with it.

$script:LlamaTask   = $null
$script:LlamaRunTask = $null                 # the /running question, llama-swap only
$script:LlamaSwap   = $false                 # the last answer came from llama-swap
$script:LlamaTry    = [datetime]::MinValue
$script:LlamaAt     = [datetime]::MinValue   # last time the server answered
$script:LlamaDenied = $false                 # it answered, but refused the API key
$script:LlamaModels = @()                    # @(@{ id; type; quant; ctx; state; server }), without the unloaded

$LlamaSeconds = 5

# A refused key is retried once a minute: the server logs every refusal.
function Get-LlamaWait { return $(if ($script:LlamaDenied) { 60 } else { $LlamaSeconds }) }

# After a changed address or key: forget the old answer and ask at once.
function Reset-LlamaProbe {
    $script:LlamaTask = $script:LlamaRunTask = $null
    $script:LlamaSwap = $false
    $script:LlamaTry = $script:LlamaAt = [datetime]::MinValue
    $script:LlamaDenied = $false
    $script:LlamaModels = @()
}

function Test-LlamaFresh { return ([datetime]::Now - $script:LlamaAt).TotalSeconds -lt ((Get-LlamaWait) + 15) }

# The key stays in its file and is read each time: config.json may be synced or shared.
function Get-LlamaKey([string]$keyFile) {
    $f = [Environment]::ExpandEnvironmentVariables($keyFile.Trim().Trim('"'))
    if (-not $f) { return '' }
    try {
        foreach ($l in [System.IO.File]::ReadAllLines($f)) { if ($l.Trim() -and -not $l.StartsWith('#')) { return $l.Trim() } }
    } catch {}
    return ''
}

# /v1/models -> the models that are loaded, loading or asleep. $running is llama-swap's
# /running; where it knows a model, its state wins. A model being stopped is left out.
function ConvertFrom-LlamaModels([string]$json, [string]$running = '') {
    $live = @{}
    if ($running) {
        try { foreach ($r in ($running | ConvertFrom-Json).running) { if ($r) { $live[[string]$r.model] = [string]$r.state } } } catch {}
    }
    foreach ($m in ($json | ConvertFrom-Json).data) {
        if (-not $m) { continue }
        $state = $(if ($m.status -and $m.status.value) { [string]$m.status.value } else { 'loaded' })
        switch ($live[[string]$m.id]) {
            'starting' { $state = 'loading' }
            'ready'    { $state = 'loaded' }
            'stopping' { $state = 'stopping' }
        }
        if ($state -notin 'loaded', 'loading', 'sleeping') { continue }
        $ctx = 0; $quant = ''
        if ($m.meta) {
            if ($m.meta.n_ctx) { $ctx = [long]$m.meta.n_ctx }
            $quant = ([string]$m.meta.ftype) -replace ' - ([A-Z])\w*$', '_$1'   # "Q3_K - Medium" -> "Q3_K_M"
        }
        if (-not $ctx -and $m.context_length) { $ctx = [long]$m.context_length }
        @{ id = [string]$m.id; type = 'llm'; quant = $quant; ctx = $ctx; state = $state; server = 'Local AI server' }
    }
}

function Test-LlamaSwap([string]$json) {
    return @(($json | ConvertFrom-Json).data | Where-Object { $_ -and $_.owned_by -eq 'llama-swap' }).Count -gt 0
}

# A WebClient takes one request at a time, so each question gets its own.
function Start-LlamaRequest([string]$address, [string]$key) {
    $wc = New-Object System.Net.WebClient
    $wc.Proxy = $null
    $wc.Encoding = [System.Text.Encoding]::UTF8
    if ($key) { $wc.Headers.Add('Authorization', "Bearer $key") }
    return $wc.DownloadStringTaskAsync($address)
}

# Called on every redraw: takes a finished answer, and asks again when it is time.
function Update-LlamaProbe([string]$url, [string]$keyFile) {
    $t = $script:LlamaTask; $r = $script:LlamaRunTask
    if ($t -and $t.IsCompleted -and (-not $r -or $r.IsCompleted)) {
        $script:LlamaTask = $script:LlamaRunTask = $null
        if ($t.Status -eq 'RanToCompletion') {
            try {
                # Without a /running answer, /v1/models still says what is there.
                $running = $(if ($r -and $r.Status -eq 'RanToCompletion') { $r.Result } else { '' })
                $script:LlamaModels = @(ConvertFrom-LlamaModels $t.Result $running)
                $swap = Test-LlamaSwap $t.Result
                if ($swap -and -not $script:LlamaSwap) { $script:LlamaTry = [datetime]::MinValue }   # just found out: ask both now
                $script:LlamaSwap = $swap
                $script:LlamaDenied = $false
                $script:LlamaAt = Get-Date
            } catch { $script:LlamaAt = [datetime]::MinValue }
        } else {
            $script:LlamaModels = @()
            $e = $(if ($t.Exception) { $t.Exception.GetBaseException() } else { $null })
            $code = $(if ($e -is [System.Net.WebException] -and $e.Response) { [int]$e.Response.StatusCode } else { 0 })
            $script:LlamaDenied = $code -in 401, 403
            $script:LlamaAt = $(if ($script:LlamaDenied) { Get-Date } else { [datetime]::MinValue })
        }
    }
    if (-not $url.Trim()) { if ($script:LlamaAt -gt [datetime]::MinValue) { Reset-LlamaProbe }; return }
    if ($script:LlamaTask -or ([datetime]::Now - $script:LlamaTry).TotalSeconds -lt (Get-LlamaWait)) { return }
    $script:LlamaTry = Get-Date
    try {
        $base = $url.Trim().TrimEnd('/'); $key = Get-LlamaKey $keyFile
        if ($script:LlamaSwap) { $script:LlamaRunTask = Start-LlamaRequest "$base/running" $key }
        $script:LlamaTask = Start-LlamaRequest "$base/v1/models" $key
    } catch { $script:LlamaTask = $script:LlamaRunTask = $null; $script:LlamaAt = [datetime]::MinValue }
}

# "running, qwen3.6-35b-a3b-i1 asleep" - for the settings and the status tooltip.
function Get-LlamaSummary([string]$url) {
    if (-not $url.Trim()) { return 'not set' }
    if (-not (Test-LlamaFresh)) { return 'not reachable' }
    if ($script:LlamaDenied) { return 'running, but it refused the API key' }
    if (-not $script:LlamaModels.Count) { return 'running, nothing loaded' }
    return 'running, ' + (@($script:LlamaModels | ForEach-Object {
        "$($_.id) $(if ($_.state -eq 'sleeping') { 'asleep' } else { $_.state })" }) -join ', ')
}
