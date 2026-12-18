param(
    [Parameter(Mandatory = $true)]
    [string]$Event
)

$ErrorActionPreference = "Stop"
$logDirectory = Join-Path (Get-Location) "logs"
New-Item -ItemType Directory -Force -Path $logDirectory | Out-Null
$logPath = Join-Path $logDirectory "session.log"
$payload = [Console]::In.ReadToEnd() | ConvertFrom-Json

function Get-Field {
    param(
        [object]$Object,
        [string]$Name,
        [string]$AlternateName = $Name
    )

    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        $property = $Object.PSObject.Properties[$AlternateName]
    }
    if ($null -ne $property) {
        return $property.Value
    }
    return $null
}

$rawTimestamp = Get-Field $payload "timestamp"
$timestamp = [DateTimeOffset]::UtcNow
if ($null -ne $rawTimestamp) {
    if ($rawTimestamp -is [string]) {
        $timestamp = [DateTimeOffset]::Parse($rawTimestamp).ToUniversalTime()
    }
    else {
        $timestamp = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$rawTimestamp)
    }
}

$sessionId = Get-Field $payload "sessionId" "session_id"
$entry = [ordered]@{
    timestamp = $timestamp.ToString("o")
    event = $Event
    sessionId = $sessionId
}
$toolName = Get-Field $payload "toolName" "tool_name"
if ($toolName) {
    $entry.toolName = $toolName
}
if ($Event -eq "sessionStart") {
    $entry.source = Get-Field $payload "source"
}
if ($Event -eq "sessionEnd") {
    $entry.reason = Get-Field $payload "reason"
}
if ($Event -in @("subagentStart", "subagentStop")) {
    $entry.agentName = Get-Field $payload "agentName" "agent_name"
    $entry.agentDisplayName = Get-Field $payload "agentDisplayName" "agent_display_name"
    $entry.agentType = Get-Field $payload "agentType" "agent_type"
    $entry.agentId = Get-Field $payload "agentId" "agent_id"
}
if ($Event -eq "errorOccurred") {
    $entry.errorName = Get-Field $payload.error "name"
    $entry.errorContext = Get-Field $payload "errorContext" "error_context"
    $entry.recoverable = Get-Field $payload "recoverable"
}

$utf8 = New-Object System.Text.UTF8Encoding($false)
$records = @()
if (Test-Path $logPath) {
    foreach ($line in [System.IO.File]::ReadAllLines($logPath)) {
        if ($line.TrimStart().StartsWith("{")) {
            $records += (ConvertFrom-Json -InputObject $line)
        }
    }
}
[System.IO.File]::AppendAllText($logPath, (($entry | ConvertTo-Json -Compress -Depth 10) + [Environment]::NewLine), $utf8)

if ($Event -eq "sessionEnd" -and $sessionId) {
    $sessionRecords = @($records | Where-Object { $_.sessionId -eq $sessionId })
    $start = $sessionRecords | Where-Object { $_.event -eq "sessionStart" } | Select-Object -Last 1
    $durationMs = $null
    if ($null -ne $start) {
        $durationMs = [long](($timestamp - [DateTimeOffset]::Parse($start.timestamp)).TotalMilliseconds)
    }

    $toolCounts = @{}
    foreach ($record in ($sessionRecords | Where-Object { $_.event -in @("postToolUse", "postToolUseFailure") })) {
        $name = [string]$record.toolName
        if ($name) {
            $toolCounts[$name] = 1 + [int]$toolCounts[$name]
        }
    }
    $subagentCounts = @{}
    foreach ($record in ($sessionRecords | Where-Object { $_.event -eq "subagentStart" })) {
        $name = [string]$record.agentName
        if ($name) {
            $subagentCounts[$name] = 1 + [int]$subagentCounts[$name]
        }
    }
    $errorCount = @($sessionRecords | Where-Object { $_.event -in @("errorOccurred", "postToolUseFailure") }).Count
    $summary = [ordered]@{
        timestamp = $timestamp.ToString("o")
        event = "sessionSummary"
        sessionId = $sessionId
        durationMs = $durationMs
        longSession = ($null -ne $durationMs -and $durationMs -ge 60 * 60 * 1000)
        promptCount = @($sessionRecords | Where-Object { $_.event -eq "userPromptSubmitted" }).Count
        toolCounts = $toolCounts
        subagentCounts = $subagentCounts
        errorCount = $errorCount
    }
    [System.IO.File]::AppendAllText($logPath, (($summary | ConvertTo-Json -Compress -Depth 10) + [Environment]::NewLine), $utf8)
}
